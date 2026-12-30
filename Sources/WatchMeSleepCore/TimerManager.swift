import Foundation
import os
import AppKit

@MainActor
public class TimerManager: ObservableObject {
    public static let shared = TimerManager()

    /// How long before the timer runs out the warning shows and the volume fades.
    public static let finalPhaseDuration: TimeInterval = 60
    /// The lengths offered for one click, in hours: the panel's buttons and
    /// the status item's menu list the same ones (UX-11).
    public static let presetHours: [Double] = [0.25, 0.5, 1, 1.5, 2, 3, 4, 6]
    /// How far the timer moves when someone is still using the Mac at zero.
    /// Someone at the Mac when their own timer ends is unlikely to sleep
    /// within 15 minutes; 30 halves the warnings.
    public static let postponeMinutes = 30
    /// A deadline missed by this much passed while nothing ticked: the Mac was
    /// asleep. Well above the few seconds App Nap may delay a tick.
    static let overdueAfter: TimeInterval = 2 * 60

    @Published public var isTimerActive: Bool = false
    @Published public var remainingTime: TimeInterval = 0
    @Published public var totalTime: TimeInterval = 0
    /// The last `finalPhaseDuration` seconds: the warning is up and the volume fades.
    public var isInFinalPhase: Bool { finalPhaseStart != nil }
    /// Someone used the Mac during the final phase, so the timer will be postponed
    /// at zero instead of sleeping the Mac.
    @Published public private(set) var isUserActive: Bool = false
    /// Work holds the Mac awake, so zero will only turn the display off (UX-04):
    /// what the panel and the warning promise follows this, not "sleep".
    @Published public private(set) var endsWithDisplayOff: Bool = false
    /// The night watch starts its timers because nobody seemed to use the
    /// Mac, so anyone there stops them, the way a TV's auto-off counts from the
    /// last interaction. A timer set by hand is an intent and keeps running.
    @Published public private(set) var stopsOnInput = false

    private var timer: Timer?
    private var targetDate: Date?
    private var finalPhaseStart: Date?
    private var finalPhaseCheck: FinalPhaseCheck?
    /// Bumped per timer, so a late answer to an earlier final phase check
    /// cannot mark a later timer.
    private var generation = 0

    /// Asked once per final minute by whoever started the timer; it calls back
    /// when it finds someone still there (the night watch's camera look).
    public typealias FinalPhaseCheck = (_ someoneThere: @escaping () -> Void) -> Void

    /// Why a timer stopped before zero, for the journal.
    public enum StopReason: String {
        case byHand = "stopped by hand"
        case replaced
        case input
        case openEyes = "open eyes"
        case mediaStarted = "media started"
        case sleptThrough = "ran out while the Mac slept"
        case watchDisabled = "night watch disabled"
        case napEnded = "nap ended"
        case bedtimeEnded = "bedtime ended"
        case keepingSound = "keeping sound playing"
    }

    public enum SleepKind {
        /// The timer ran out: sleep, or only turn the display off while work
        /// holds the Mac awake.
        case unlessWorkHolds
        /// Someone pressed Sleep Now: they are awake and chose it.
        case always
    }

    /// A timer of either kind ran out and is about to sleep the Mac or its display.
    var onFinish: () -> Void = {}

    // Seam for tests: performs the sleep. Defaults to putting the computer to
    // sleep; tests override it so the suite never sleeps the machine.
    var sleepHandler: (SleepKind) -> Void = { _ in }
    var powerCommand: (String) async -> Result<Void, PowerCommand.Failure> = { await PowerCommand.run($0) }
    var showPowerFailure: (String, String) -> Void = { presentPowerFailure($0, detail: $1) }

    // Seam for tests: the current-time provider. Production uses the wall clock;
    // tests inject a controllable clock so they can advance time synchronously
    // instead of waiting on a real `Timer` (which is flaky under CI load).
    var now: () -> Date = Date.init

    // Seam for tests: seconds since the last keyboard or mouse input.
    var idleSecondsProvider: () -> TimeInterval = { SystemSignals.idleSeconds() }

    // Seam for tests: processes holding the Mac awake with work.
    var workHolders: () -> [String] = { SystemSignals.wakeHolders().work }
    private var lastWorkCheck: Date = .distantPast
    /// Work starts and stops slowly; the promise need not track it by the second.
    private static let workCheckInterval: TimeInterval = 15

    // Seam for tests: the output volume the final phase fades.
    var volume: VolumeControl = SystemVolumeFader()

    private init() {
        sleepHandler = { [weak self] kind in self?.putComputerToSleep(kind) }
        // The display waking counts too: with work holding the Mac, only the
        // display went off and the system never slept.
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            let center = NSWorkspace.shared.notificationCenter
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleWake() }
            }
        }
    }

    public func startTimer(hours: Double, stopsOnInput: Bool = false, finalPhaseCheck: FinalPhaseCheck? = nil) {
        stopTimer(reason: .replaced)
        Journal.shared.record("timer.start", [
            "minutes": hours * 60, "stopsOnInput": stopsOnInput, "looksInFinalMinute": finalPhaseCheck != nil
        ])
        generation += 1
        self.stopsOnInput = stopsOnInput
        refreshEndAction(force: true)
        self.finalPhaseCheck = finalPhaseCheck

        totalTime = hours * 3600
        remainingTime = totalTime
        targetDate = now().addingTimeInterval(totalTime)
        isTimerActive = true

        // Scheduled on the main run loop, so it fires on the main thread.
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTimer() }
        }

        notifyTimerUpdated()
    }

    /// - Parameter reason: why, for the journal.
    public func stopTimer(reason: StopReason = .byHand) {
        if isTimerActive {
            Journal.shared.record("timer.stop", ["reason": reason.rawValue, "remaining": Int(remainingTime)])
        }
        deactivate()
        volume.restore()
    }

    /// Clears the timer state but keeps the volume faded, for the paths that
    /// sleep the Mac: the volume comes back on wake, not just before sleep.
    private func deactivate() {
        timer?.invalidate()
        timer = nil
        isTimerActive = false
        remainingTime = 0
        totalTime = 0
        targetDate = nil
        stopsOnInput = false
        finalPhaseCheck = nil
        endFinalPhase()
        notifyTimerUpdated()
    }

    /// Someone is still there during the final minute (input, or the final
    /// phase check): the volume comes back and zero postpones instead of sleeping.
    /// The night watch's timer stops instead, at any time.
    func markUserActive(_ how: StopReason = .input) {
        if stopsOnInput {
            Logger.app("timer").info("Someone is at the Mac; stopping the night watch's timer")
            stopTimer(reason: how)
            return
        }
        guard isInFinalPhase, !isUserActive else { return }
        Journal.shared.record("timer.someoneThere", ["how": how.rawValue])
        isUserActive = true
        volume.restore()
        notifyTimerUpdated()
    }

    /// A wake is direct evidence of sleep, even when it crossed the deadline
    /// by less than the late-tick allowance used for App Nap.
    func handleWake() {
        if let targetDate, targetDate <= now() {
            stopTimer(reason: .sleptThrough)
            return
        }
        volume.restore()
    }

    // Seam for tests: run one timer update cycle synchronously, as the scheduled
    // `Timer` would. Lets tests drive completion by advancing the injected clock
    // and calling this directly, without waiting on wall-clock time.
    func tick() {
        updateTimer()
    }

    private func updateTimer() {
        guard let targetDate = targetDate else {
            stopTimer()
            return
        }

        remainingTime = targetDate.timeIntervalSince(now())
        refreshEndAction(force: false)

        if remainingTime < -Self.overdueAfter {
            // Ran out while the Mac slept (lid closed, Apple menu): its job is
            // done, and sleeping now would put a just-woken Mac straight back.
            Logger.app("timer").info("Timer ran out during sleep; stopping it")
            stopTimer(reason: .sleptThrough)
            return
        }

        // Added time moves both, so this stays the start.
        if stopsOnInput, userWasActive(since: targetDate.addingTimeInterval(-totalTime)) {
            markUserActive()
            return
        }

        if remainingTime <= 0 {
            finish()
            return
        }

        if remainingTime <= Self.finalPhaseDuration {
            updateFinalPhase()
        } else if finalPhaseStart != nil {
            // Time was added during the warning.
            endFinalPhase()
            volume.restore()
        }

        notifyTimerUpdated()
    }

    private func refreshEndAction(force: Bool) {
        guard force || now().timeIntervalSince(lastWorkCheck) >= Self.workCheckInterval else { return }
        lastWorkCheck = now()
        let displayOnly = !workHolders().isEmpty
        if endsWithDisplayOff != displayOnly { endsWithDisplayOff = displayOnly }
    }

    private func updateFinalPhase() {
        if finalPhaseStart == nil {
            finalPhaseStart = now()
            Journal.shared.record("timer.finalMinute", ["endsWithDisplayOff": endsWithDisplayOff])
            let asked = generation
            finalPhaseCheck? { [weak self] in
                guard let self, self.generation == asked else { return }
                self.markUserActive(.openEyes)
            }
        }

        if userWasActive(since: finalPhaseStart) {
            markUserActive()
        } else if !isUserActive {
            volume.fade(to: remainingTime / Self.finalPhaseDuration)
        }
    }

    private func endFinalPhase() {
        finalPhaseStart = nil
        isUserActive = false
    }

    /// Any keyboard or mouse input after `start`. A timer that skipped its final
    /// phase (a tick missed across it) looks back one phase length instead.
    private func userWasActive(since start: Date?) -> Bool {
        let window = start.map { now().timeIntervalSince($0) } ?? Self.finalPhaseDuration
        return idleSecondsProvider() < window
    }

    /// Zero: sleep, unless someone used the Mac during the warning. Sleeping a
    /// Mac in active use is never what the timer was set for, so it moves on by
    /// `postponeMinutes` instead.
    private func finish() {
        if isUserActive || userWasActive(since: finalPhaseStart) {
            Logger.app("timer").info("Mac in use at zero; postponing \(Self.postponeMinutes) minutes")
            Journal.shared.record("timer.postponed", ["minutes": Self.postponeMinutes])
            extend(minutes: Self.postponeMinutes, from: now())
            return
        }
        deactivate()
        onFinish()
        sleepHandler(.unlessWorkHolds)
    }

    /// Sleeps the Mac. At the end of a timer, while work holds the Mac awake
    /// (`caffeinate`, a download, a build), only the display goes off: sleeping
    /// would cut that work off, and the Mac sleeps by itself once it lets go.
    func putComputerToSleep(_ kind: SleepKind) {
        // The same reading `endsWithDisplayOff` promised from.
        let work = kind == .unlessWorkHolds ? workHolders() : []
        let command = work.isEmpty ? "sleepnow" : "displaysleepnow"
        Journal.shared.record("sleep.request", ["command": command, "work": work, "byHand": kind == .always])
        if !work.isEmpty {
            let holders = work.joined(separator: ", ")
            Logger.app("timer").info("Work holds the Mac awake (\(holders, privacy: .public)); display off only")
        }

        Task {
            switch await powerCommand(command) {
            case .success:
                Journal.shared.record("sleep", ["command": command, "work": work, "byHand": kind == .always])
            case .failure(let failure):
                volume.restore()
                Journal.shared.record("sleep.failed", ["command": command, "error": failure.message])
                Logger.app("timer").error(
                    "Power command \(command, privacy: .public) failed: \(failure.message, privacy: .public)"
                )
                showPowerFailure(command, failure.message)
            }
        }
    }

    private static func presentPowerFailure(_ command: String, detail: String) {
        let policy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = command == "displaysleepnow"
            ? "Couldn't turn off your display" : "Couldn't put your Mac to sleep"
        alert.informativeText = "\(detail)\n\nChoose Apple menu > Sleep instead."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
        NSApp.setActivationPolicy(policy)
    }

    private func notifyTimerUpdated() {
        NotificationCenter.default.post(name: .timerUpdated, object: nil)
    }

    public func addTime(minutes: Int) {
        guard isTimerActive, let currentTarget = targetDate else { return }
        extend(minutes: minutes, from: currentTarget)
    }

    /// Moves the deadline to `minutes` after `base`: the current deadline when
    /// time is added, now when a timer that ran out is postponed.
    private func extend(minutes: Int, from base: Date) {
        let extra = TimeInterval(minutes * 60)
        targetDate = base.addingTimeInterval(extra)
        totalTime += extra
        updateTimer()
    }

    /// Sleeps the Mac now, as asked, and drops any running timer, so it cannot
    /// fire again the moment the Mac wakes.
    public func sleepNow() {
        deactivate()
        sleepHandler(.always)
    }
}

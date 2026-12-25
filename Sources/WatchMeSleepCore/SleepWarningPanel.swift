import AppKit
import SwiftUI

/// The warning shown for the timer's final minute, in the top-right corner where
/// notifications appear. It is a panel rather than a notification because the
/// Sleep focus and full-screen video both hide notifications, and that is
/// exactly when this one matters.
///
/// The panel never becomes key, so a video player keeps its keyboard (Space
/// still pauses) while the buttons stay clickable.
@MainActor
public final class SleepWarningController {
    /// One panel per display: a film may be on a TV while the Mac sits aside.
    private var panels: [NSPanel] = []
    private let width: CGFloat = 320
    /// Gap from the top-right corner of the visible screen, in points.
    private let screenEdgeInset: CGFloat = 12

    public init() {}

    /// Show a panel in the corner of every display, pinned there as its height
    /// follows the text.
    public func show() {
        let screens = NSScreen.screens
        if panels.count != screens.count {
            close()
            panels = screens.map { _ in makePanel() }
        }
        for (panel, screen) in zip(panels, screens) {
            panel.contentView?.layoutSubtreeIfNeeded()
            let visibleFrame = screen.visibleFrame
            panel.setFrameTopLeftPoint(NSPoint(
                x: visibleFrame.maxX - width - screenEdgeInset,
                y: visibleFrame.maxY - screenEdgeInset
            ))
            if !panel.isVisible { panel.orderFrontRegardless() }
        }
    }

    public func close() {
        panels.forEach { $0.orderOut(nil) }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 120),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.configureAsStatusPanel()
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior.formUnion([.stationary, .ignoresCycle])
        panel.contentViewController = PanelHostController(rootView: SleepWarningView(), width: width)
        return panel
    }
}

struct SleepWarningView: View {
    @ObservedObject private var timerManager = TimerManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: timerManager.endsWithDisplayOff ? "display" : "moon.zzz.fill")
                    .font(.title2)
                    .foregroundStyle(Color.secondaryText)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(timerManager.warningTitle())
                        .accessibilityLabel(timerManager.warningTitle(spoken: true))
                        .font(.headline)
                        .monospacedDigit()
                    Text(timerManager.warningSubtitle)
                        .font(.callout)
                        .foregroundStyle(Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)

            // The night watch's timer stops at the first touch of the mouse, so
            // its buttons could never be reached: it says how to stop it instead.
            if !timerManager.stopsOnInput {
                buttons
            }
        }
        // Without the buttons nothing else spans the width; keep the text at the leading edge.
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Spacer()
            Button(postponeText) {
                timerManager.addTime(minutes: TimerManager.postponeMinutes)
            }
            // The panel's matching add-time button, written and named the same way (UX-08, UX-15).
            .durationAccessibility(visible: postponeText,
                                   spoken: "Add " + DurationFormat.words(minutes: TimerManager.postponeMinutes))
            .accessibilityIdentifier("postponeSleep")

            Button("Sleep Now") {
                timerManager.sleepNow()
            }
            .readableProminentAction()
            .accessibilityIdentifier("sleepNow")
        }
        .controlSize(.regular)
        // The panel is nonactivating and never key, which drew the prominent
        // button as an inactive gray one beside +30m.
        .environment(\.appearsActive, true)
    }

    private var postponeText: String {
        "+" + DurationFormat.compact(minutes: TimerManager.postponeMinutes)
    }

}

extension TimerManager {
    /// What zero really does (UX-04): with work holding the Mac, only the
    /// display goes off, so the warning must not promise sleep.
    /// - Parameter spoken: "55 seconds" for VoiceOver rather than "55 s".
    func warningTitle(spoken: Bool = false) -> String {
        if isUserActive { return "Your Mac will stay awake" }
        let left = spoken
            ? DurationFormat.spokenCountdown(remainingTime)
            : "\(DurationFormat.wholeSeconds(remainingTime)) s"
        return endsWithDisplayOff ? "Turning the display off in \(left)" : "Going to sleep in \(left)"
    }

    /// The sentence under "Sleep timer running" on the panel.
    var statusDetail: String {
        if stopsOnInput { return "It stops once you use your Mac." }
        if isUserActive { return "You are using your Mac, so it stays awake." }
        return isInFinalPhase
            ? "Using your Mac now postpones it."
            : "A minute before the end you can keep the Mac awake."
    }

    var warningSubtitle: String {
        if isUserActive {
            return "You are using your Mac, so it stays awake for another "
                + "\(DurationFormat.words(minutes: TimerManager.postponeMinutes))."
        }
        if stopsOnInput {
            return "Touch the mouse or keyboard to stop the timer."
        }
        return "Use the mouse or keyboard to keep it awake."
    }
}

import SwiftUI
import AppKit
import AVFoundation

/// Requests the settings window from anywhere in the UI.
public func openAppSettings() {
    NotificationCenter.default.post(name: .openSettings, object: nil)
}

/// Settings window content: the night watch, launch at login, and update checks.
public struct SettingsView: View {
    @StateObject private var supervisor = SleepSupervisor.shared
    @StateObject private var launchManager = LaunchAtLoginManager.shared
    @ObservedObject private var updater = Updater.shared
    @State private var cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
    /// The preview runs the camera, so it is shown only on request, never just
    /// because Settings opened.
    @State private var showsPreview = false

    /// The tallest the screen shows; past that the form scrolls.
    private let maxHeight: CGFloat

    public init(maxHeight: CGFloat) {
        self.maxHeight = maxHeight
    }

    public var body: some View {
        FittedHeight(width: 500, maxHeight: maxHeight) {
            Form {
                nightWatchSection
                startupSection
                updatesSection
            }
            .formStyle(.grouped)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        // Access can change in System Settings while this window is open;
        // coming back brings the app to the front.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshCameraAccess()
        }
        // Turning the camera back on must not bring the preview with it.
        .onChange(of: supervisor.isEnabled && cameraOn) { _, usable in
            if !usable { showsPreview = false }
        }
    }

    // MARK: - Night watch

    private var nightWatchSection: some View {
        Section {
            Toggle("Sleep the Mac when I fall asleep", isOn: $supervisor.isEnabled)

            if supervisor.isEnabled {
                // Any time to the minute, the way Night Shift schedules: a
                // short list of whole hours left out early sleepers, late
                // risers and day sleepers.
                LabeledContent("Bedtime") {
                    HStack(spacing: 6) {
                        timeField("Bedtime starts", minutes: $supervisor.bedtimeStart)
                        Text("to").foregroundStyle(Color.secondaryText)
                        timeField("Bedtime ends", minutes: $supervisor.bedtimeEnd)
                    }
                }
                .accessibilityIdentifier("bedtime")
                // On only where looking can really happen, so the switch never
                // claims a look the missing camera access would skip.
                Toggle("Use the camera", isOn: Binding(
                    get: { cameraOn },
                    set: { setUsesCamera($0) }
                ))
                if cameraOn {
                    LabeledContent("Camera preview") {
                        Button(showsPreview ? "Hide" : "Show") { showsPreview.toggle() }
                            .accessibilityIdentifier("toggleCameraPreview")
                    }
                    if showsPreview {
                        CameraPreviewRow()
                    }
                }
                Picker("When only sound plays", selection: $supervisor.keepsSoundPlaying) {
                    Text("Stop it once I'm asleep").tag(false)
                    Text("Keep it playing").tag(true)
                }
                .accessibilityIdentifier("soundChoice")
            }
        } header: {
            Text("Night watch")
        } footer: {
            Text(nightWatchFooter).foregroundStyle(Color.secondaryText)
        }
    }

    /// The camera will really look: chosen, and access given.
    private var cameraOn: Bool {
        supervisor.usesCamera && cameraAccess == .authorized
    }

    private var nightWatchFooter: String {
        let behavior = "When you stop using your Mac but \(supervisor.watchedMedia) keeps it awake, "
            + "it sleeps the Mac after a minute's warning. With work running, only the display turns off."
        // Off: what turning it on would do, not the details of hidden settings (UX-06).
        guard supervisor.isEnabled else { return behavior }
        // A bedtime that never comes is the one thing to say (UX-05).
        guard supervisor.bedtimeMinutes > 0 else {
            return "Bedtime starts and ends at the same time, so the night watch never runs. "
                + "Choose a different end time."
        }
        let base = "Every day, \(DurationFormat.words(minutes: supervisor.bedtimeMinutes)). " + behavior
        guard supervisor.usesCamera else { return base }
        if cameraAccess == .denied || cameraAccess == .restricted {
            return base + " Camera access is off in System Settings, so it decides without looking."
        }
        guard cameraOn else { return base }
        return base + " When unsure, it looks with the camera for closed eyes. Nothing is recorded."
    }

    /// Asks for camera access here, while the person is choosing it, so the
    /// nightly look never has to prompt.
    private func setUsesCamera(_ enabled: Bool) {
        supervisor.usesCamera = enabled
        guard enabled else { return }
        switch cameraAccess {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { _ in
                DispatchQueue.main.async { refreshCameraAccess() }
            }
        case .denied, .restricted:
            // The app cannot ask again; the person grants it in System Settings.
            if let url = CameraWatcher.cameraPrivacySettingsURL {
                NSWorkspace.shared.open(url)
            }
        default:
            break
        }
    }

    private func refreshCameraAccess() {
        cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
    }

    // MARK: - Startup

    private var startupSection: some View {
        Section {
            // Shows what macOS actually did: a refused change flips back and says why.
            Toggle("Launch at login", isOn: Binding(
                get: { launchManager.isEnabled },
                set: { launchManager.setEnabled($0) }
            ))
        } header: {
            Text("Startup")
        } footer: {
            Text(launchManager.errorMessage.map { "Couldn't change this: \($0)" }
                 ?? "Start Watch Me Sleep automatically when you log in to your Mac.")
                .foregroundStyle(Color.secondaryText)
        }
    }

    // MARK: - Updates

    private var updatesSection: some View {
        Section {
            LabeledContent("Version", value: updater.version)
            Toggle("Check for updates automatically", isOn: Binding(
                get: { updater.automaticallyChecks },
                set: { updater.automaticallyChecks = $0 }
            ))
            // Opens Sparkle's update window, so the title ends with an ellipsis.
            Button("Check for Updates…") {
                updater.checkForUpdates()
            }
        } header: {
            Text("Updates")
        } footer: {
            Text("Checks once a day and installs a new version when you choose to.")
                .foregroundStyle(Color.secondaryText)
        }
    }

    private func timeField(_ label: String, minutes: Binding<Int>) -> some View {
        DatePicker(label, selection: Binding(
            get: { BedtimeFormat.date(minutes.wrappedValue) },
            set: { minutes.wrappedValue = BedtimeFormat.minutes(of: $0) }
        ), displayedComponents: .hourAndMinute)
        .labelsHidden()
        // The system's own time field with arrows sizes itself to the text; the
        // bare `.field` style cut "10:00 PM" off at its right edge.
        .datePickerStyle(.stepperField)
    }
}

/// A form as tall as its content, up to `maxHeight`; past that it scrolls. One
/// point is added because the ideal height came out a fraction short on a
/// Retina display, and the form then kept a scroll bar with nothing to scroll.
private struct FittedHeight: Layout {
    let width: CGFloat
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? 0
        return CGSize(width: width, height: min(ideal.rounded(.up) + 1, maxHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

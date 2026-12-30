import Combine
import os
import SwiftUI
import WatchMeSleepCore

@main
struct WatchMeSleepApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        // The app is a menu-bar accessory; all UI lives in the status-bar panel
        // and a settings window the delegate manages. This scene just satisfies the
        // App requirement; its App-menu item is rerouted so Settings… (⌘,) opens
        // the real settings window, as the HIG expects, not this empty scene.
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { openAppSettings() }
                    .keyboardShortcut(",")
            }
            // The default item opened "Help isn’t available" (UX-09); the
            // README is the app's documentation.
            CommandGroup(replacing: .help) {
                Button("Watch Me Sleep Help") {
                    if let url = URL(string: "https://github.com/wiltodelta/watch-me-sleep#readme") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }
}

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var panel: MenuBarPanelController!
    /// Built for the final minute only: hidden, its view would still re-render
    /// on every tick of a timer that may run for hours.
    private var sleepWarning: SleepWarningController?
    private var timerManager = TimerManager.shared
    private var supervisor = SleepSupervisor.shared
    private var statusObservation: AnyCancellable?

    private func isAnotherInstanceRunning() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else {
            return false
        }

        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)

        // More than one instance means another is already running
        return instances.count > 1
    }

    /// The arrowless dropdown panel; capture-screenshots.sh finds it by this
    /// width. Its half-opaque backing lets the glass show; the denser
    /// `panelSecondaryText` keeps 4.5:1 over black, gray and white backdrops
    /// (docs/ui-architecture.md). The sleep warning keeps the default backing.
    private static func makeDropdownPanel() -> MenuBarPanelController {
        MenuBarPanelController(rootView: ContentView(), size: NSSize(width: 360, height: 420),
                               contentBackgroundOpacity: 0.5)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Prevent multiple instances
        if isAnotherInstanceRunning() {
            Logger.app("app").info("Another instance is running; quitting this one")
            NSApp.terminate(nil)
            return
        }

        configureScreenshotAppearance()

        // Hide dock icon
        NSApp.setActivationPolicy(.accessory)

        // Check launch at login status
        LaunchAtLoginManager.shared.checkStatus()

        // Create status bar item
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem.button {
            if let originalImage = NSImage(named: "MenuIcon"),
               let image = originalImage.copy() as? NSImage {
                image.size = NSSize(width: 18, height: 18)
                button.image = image
            }
            button.action = #selector(togglePanel)
            button.target = self
            // VoiceOver reads the image-only button by this label (HIG: provide an
            // accessibility label for every icon); the countdown is its value.
            button.setAccessibilityLabel("Watch Me Sleep")
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            addShowMenuAction(to: button)
        }

        panel = Self.makeDropdownPanel()

        // Update icon when timer changes
        NotificationCenter.default.addObserver(
            forName: .timerUpdated,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateStatusItem()
                self?.updateSleepWarning()
            }
        }

        // Open the settings window when the panel requests it
        NotificationCenter.default.addObserver(
            forName: .openSettings,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.showSettingsWindow() }
        }

        updateStatusItem()

        // The night watch: sleep the Mac once nobody is using it at bedtime.
        supervisor.startMonitoring()
        // The tooltip says what the panel's status says, bedtime included, so it
        // follows every change, not only the status.
        statusObservation = supervisor.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            self?.statusItem.button?.toolTip = self?.supervisor.statusTitle
        }

        // Sparkle's daily checks (Updater).
        Updater.shared.start()

        // The opt-in diary for debugging a real night (docs/diagnostics.md).
        Journal.shared.observeSystem()
        var launch = supervisor.settingsSnapshot
        launch["version"] = Updater.shared.version
        Journal.shared.record("launch", launch)

        askSoundChoiceOnce()
    }

    /// A development-only capture override. Shipping builds always follow the system.
    private func configureScreenshotAppearance() {
        guard Bundle.main.bundleIdentifier == "com.wiltodelta.watchmesleep.dev",
              let theme = UserDefaults.standard.string(forKey: "Screenshot.appearance") else { return }
        let appearances: [String: NSAppearance.Name] = ["light": .aqua, "dark": .darkAqua]
        if let name = appearances[theme] {
            NSApp.appearance = NSAppearance(named: name)
        }
    }

    /// Whether sound alone (white noise, an audiobook) should stop once the
    /// person is asleep is theirs to say, and before the first night: asked
    /// once, then kept and changeable in Settings and the panel.
    private func askSoundChoiceOnce() {
        guard supervisor.isEnabled, !supervisor.soundChoiceAsked else { return }
        supervisor.soundChoiceAsked = true

        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "When only sound is playing at bedtime"
        alert.informativeText = "A podcast, an audiobook or white noise, with no video. Once you fall asleep, "
            + "should the Mac go to sleep and stop it, or keep it playing? You can change this in Settings."
        alert.addButton(withTitle: "Stop It Once I'm Asleep")
        alert.addButton(withTitle: "Keep It Playing")
        supervisor.keepsSoundPlaying = alert.runModal() == .alertSecondButtonReturn
        Journal.shared.record("soundChoice", ["keepsSoundPlaying": supervisor.keepsSoundPlaying])
        NSApp.setActivationPolicy(.accessory)
    }

    private func updateSleepWarning() {
        if timerManager.isInFinalPhase {
            if sleepWarning == nil { sleepWarning = SleepWarningController() }
            sleepWarning?.show()
        } else if let warning = sleepWarning {
            warning.close()
            sleepWarning = nil
        }
    }

    /// Quitting drops the timer; put back any volume its final minute lowered.
    func applicationWillTerminate(_ notification: Notification) {
        timerManager.stopTimer()
    }

    /// The status item can be hidden by the system or by the person, so relaunching
    /// the app (Finder, Spotlight) must still reach its UI (HIG: avoid relying on
    /// the presence of menu bar extras).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettingsWindow()
        return false
    }

    @objc func togglePanel() {
        // Right-click shows a quick-action menu instead of the panel.
        if NSApp.currentEvent?.type == .rightMouseUp {
            panel.close()
            showQuickMenu()
            return
        }

        guard let button = statusItem.button else { return }
        if panel.isShown {
            panel.close()
        } else {
            supervisor.refreshStatus()
            panel.show(relativeTo: button)
        }
    }

    /// The right-click menu answers only to a real right click, so VoiceOver
    /// reaches it through this action (the Actions rotor).
    private func addShowMenuAction(to button: NSStatusBarButton) {
        button.setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Show Menu") { [weak self] in
                self?.showQuickMenu()
                return true
            }
        ])
    }

    private func showQuickMenu() {
        guard let button = statusItem.button else { return }

        supervisor.refreshStatus()
        let menu = NSMenu()

        // What the night watch is doing, as on the panel (UX-11).
        let status = NSMenuItem(title: supervisor.statusTitle, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        if timerManager.isTimerActive {
            let stop = NSMenuItem(title: "Stop Timer", action: #selector(quickStopTimer), keyEquivalent: "")
            stop.target = self
            setMenuSymbol("stop.circle", on: stop)
            menu.addItem(stop)
        } else {
            let startItem = NSMenuItem(title: "Start Timer", action: nil, keyEquivalent: "")
            setMenuSymbol("timer", on: startItem)
            let submenu = NSMenu()
            // The panel's presets, written the same way (UX-08, UX-11).
            for hours in TimerManager.presetHours {
                let title = DurationFormat.compact(hours: hours)
                let item = NSMenuItem(title: title, action: #selector(quickStartTimer(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = hours
                submenu.addItem(item)
            }
            menu.addItem(startItem)
            menu.setSubmenu(submenu, for: startItem)
        }

        menu.addItem(.separator())

        let settings = NSMenuItem(title: "Settings…", action: #selector(showSettingsWindow), keyEquivalent: ",")
        settings.target = self
        setMenuSymbol("gearshape", on: settings)
        menu.addItem(settings)

        let update = NSMenuItem(title: Updater.shared.pendingVersion == nil ? "Check for Updates…" : "Install Update…",
                                action: #selector(quickCheckForUpdates), keyEquivalent: "")
        update.target = self
        let updateSymbol = Updater.shared.pendingVersion == nil ? "arrow.triangle.2.circlepath" : "arrow.down.circle"
        setMenuSymbol(updateSymbol, on: update)
        if let version = Updater.shared.pendingVersion { update.toolTip = "Version \(version) is available" }
        menu.addItem(update)

        // The standard selector lets macOS 26+ give the item its system icon.
        menu.addItem(NSMenuItem(title: "Quit Watch Me Sleep",
                                action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        // Keep images in the timer and app-action groups, leaving the status
        // row and separators to the system's default visibility.
        for item in menu.items where item.image != nil || item.action == #selector(NSApplication.terminate(_:)) {
            showsImage(item)
        }

        // macOS 26 status menus take the menu bar's appearance, dark over a
        // dark wallpaper on a light system; this one follows the system, like
        // the panel and every other window of the app.
        menu.appearance = NSApp.effectiveAppearance
        // Shown as the status item's own menu, so macOS places it under the
        // icon (docs/ui-architecture.md).
        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    /// macOS 26+ menus show icons for common actions; `terminate:` gets its icon
    /// from the system, so the other top-level items need one to keep the
    /// column aligned. Earlier releases draw menus without icons.
    private func setMenuSymbol(_ name: String, on item: NSMenuItem) {
        if #available(macOS 26.0, *) {
            item.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        }
    }

    // macOS 27 hides menu item images unless an item asks for them
    // (NSMenuItem.preferredImageVisibility), the system's own Quit icon included;
    // set through the runtime because CI builds with an older SDK. 1 is
    // NSMenuItemImageVisibilityVisible, as in translate-like-me's StatusMenu.showsImage.
    private func showsImage(_ item: NSMenuItem) {
        guard item.responds(to: NSSelectorFromString("setPreferredImageVisibility:")) else { return }
        item.setValue(1, forKey: "preferredImageVisibility")
    }

    @objc private func quickStartTimer(_ sender: NSMenuItem) {
        guard let hours = sender.representedObject as? Double else { return }
        timerManager.startTimer(hours: hours)
    }

    @objc private func quickStopTimer() {
        timerManager.stopTimer()
    }

    @objc private func quickCheckForUpdates() {
        Updater.shared.checkForUpdates()
    }

    private var settingsWindow: NSWindow?

    @objc private func showSettingsWindow() {
        LaunchAtLoginManager.shared.checkStatus()
        // Dismiss the dropdown panel so it doesn't linger behind the settings window.
        panel.close()

        if settingsWindow == nil {
            let style: NSWindow.StyleMask = [.titled, .closable]
            let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1024, height: 768)
            let maxHeight = NSWindow.contentRect(forFrameRect: visible, styleMask: style).height
            let hosting = NSHostingController(rootView: SettingsView(maxHeight: maxHeight))
            let window = SettingsWindow(contentViewController: hosting)
            window.title = "Watch Me Sleep Settings"
            window.styleMask = style
            window.isReleasedWhenClosed = false
            window.delegate = self
            // Centred before SwiftUI sized it, the window was a zero-size frame at
            // the screen centre that then grew right and up into the menu bar.
            window.setContentSize(hosting.view.fittingSize)
            window.center()
            settingsWindow = window
        }

        // Become a regular app while settings are open so the window reliably comes
        // to the front; revert to accessory (no dock icon) when it closes.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
        // AppKit would focus the first editable control, the bedtime field, so a
        // stray key could change bedtime; start with nothing focused instead.
        settingsWindow?.makeFirstResponder(nil)
    }

    private func updateStatusItem() {
        if let button = statusItem.button {
            let isActive = timerManager.isTimerActive
            let remaining = timerManager.remainingTime

            if let originalImage = NSImage(named: isActive ? "MenuIconActive" : "MenuIcon"),
               let image = originalImage.copy() as? NSImage {
                image.size = NSSize(width: 18, height: 18)
                button.image = image
            }

            let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            let title = isActive ? " " + DurationFormat.countdown(remaining) : ""
            button.attributedTitle = NSAttributedString(string: title, attributes: [.font: font])
            button.imagePosition = .imageLeft
            // The panel's status title (UX-10): one sentence for the same state.
            button.toolTip = supervisor.statusTitle
            button.setAccessibilityValue(isActive ? "\(DurationFormat.spokenCountdown(remaining)) remaining" : nil)
        }
    }

}

extension AppDelegate: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        // When the settings window closes, hide the dock icon again, and let
        // the window go: its views disappear with it, which turns a camera
        // preview off, and the next opening starts fresh.
        if notification.object as? NSWindow === settingsWindow {
            NSApp.setActivationPolicy(.accessory)
            settingsWindow = nil
        }
    }
}

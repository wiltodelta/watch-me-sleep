import AppKit

/// The settings window grows downward as rows appear (the camera preview), which
/// put its bottom under the Dock. Every frame it is given is moved back inside
/// the visible screen, as in translate-like-me's `SettingsWindow`.
final class SettingsWindow: NSWindow {
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(keptOnScreen(frameRect), display: flag)
    }

    override func setFrame(_ frameRect: NSRect, display displayFlag: Bool, animate animateFlag: Bool) {
        super.setFrame(keptOnScreen(frameRect), display: displayFlag, animate: animateFlag)
    }

    private func keptOnScreen(_ rect: NSRect) -> NSRect {
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return rect }
        var kept = rect
        // Above the Dock, then below the menu bar, which wins for a tall window.
        kept.origin.y = min(max(rect.minY, visible.minY), visible.maxY - rect.height)
        return kept
    }
}

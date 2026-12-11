import AppKit

/// The launcher window: borderless, full screen, floating above ordinary
/// windows but below the Dock and the menu bar.
final class LauncherPanel: NSPanel {

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

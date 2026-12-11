import AppKit
import Carbon.HIToolbox

/// Everything the user can change in the preferences window.
struct LauncherSettings: Codable, Equatable {

    /// Virtual key code of the global hot key.
    var hotKeyKeyCode: UInt32 = 49          // space
    /// Carbon modifier mask of the global hot key.
    var hotKeyModifiers: UInt32 = UInt32(optionKey)

    /// Icons per row on one page.
    var columns: Int = 7
    /// Rows per page.
    var rows: Int = 5
    /// Edge length of an icon in points.
    var iconSize: Double = 72
    /// Whether the application name is drawn below the icon.
    var showAppNames: Bool = true
    /// Whether the system application index (Spotlight / LaunchServices) is
    /// consulted in addition to the local directories.
    var spotlightIntegration: Bool = true

    static let `default` = LauncherSettings()

    var itemsPerPage: Int { max(1, columns * rows) }

    /// Human readable form of the hot key, e.g. "⌥Space".
    var hotKeyDisplayName: String {
        var text = ""
        let flags = hotKeyModifiers
        if flags & UInt32(controlKey) != 0 { text += "⌃" }
        if flags & UInt32(optionKey) != 0 { text += "⌥" }
        if flags & UInt32(shiftKey) != 0 { text += "⇧" }
        if flags & UInt32(cmdKey) != 0 { text += "⌘" }
        text += LauncherSettings.keyName(hotKeyKeyCode)
        return text
    }

    private static func keyName(_ code: UInt32) -> String {
        switch code {
        case 49: return "Space"
        case 36: return "Return"
        case 53: return "Esc"
        case 48: return "Tab"
        case 51: return "Delete"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        default:
            let letter = code - (code > 50 ? 40 : 0)
            if letter >= 0, letter < 26, let scalar = UnicodeScalar(65 + letter) {
                return String(Character(scalar))
            }
            return "Key \(code)"
        }
    }
}

extension Notification.Name {
    static let launcherSettingsDidChange = Notification.Name("ClassicLaunchpad.settingsDidChange")
}

/// Stores the settings in the user defaults of the app, so they survive a
/// restart.
final class SettingsStore {

    static let shared = SettingsStore()

    /// The place the settings live. The self test uses its own defaults, so
    /// a test run never touches the settings of the user.
    private static var defaultsProvider: UserDefaults = .standard

    /// The name of the defaults domain of the self test.
    static let toolDomain = "com.zealot.classiclaunchpad.selftest"

    /// Moves the settings of the test into their own defaults domain.
    static func useToolDefaults() {
        defaultsProvider = UserDefaults(suiteName: toolDomain) ?? .standard
    }

    /// Throws the defaults of the test away.
    static func removeToolDefaults() {
        UserDefaults.standard.removePersistentDomain(forName: toolDomain)
    }

    private let defaults: UserDefaults
    private let key = "launcher.settings"

    private(set) var settings: LauncherSettings {
        didSet {
            guard settings != oldValue else { return }
            save()
            NotificationCenter.default.post(name: .launcherSettingsDidChange, object: self)
        }
    }

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults ?? SettingsStore.defaultsProvider
        if let data = self.defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode(LauncherSettings.self, from: data) {
            settings = decoded
        } else {
            settings = .default
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
    }

    /// Whether the settings are written into the defaults.
    var isPersisted: Bool { defaults.data(forKey: key) != nil }

    func update(_ mutate: (inout LauncherSettings) -> Void) {
        var copy = settings
        mutate(&copy)
        settings = copy
    }

    func resetToDefaults() {
        settings = .default
    }
}

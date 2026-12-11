import AppKit

/// A folder the user created inside the launcher.
///
/// The applications are stored by their stable identifier, so a folder
/// survives a restart, a rescan of the application list and a move of the
/// application bundle to another directory.
struct LauncherFolder: Codable, Equatable {

    /// Stable identity of the folder.
    var id: String
    /// The name that is drawn below the folder icon.
    var name: String
    /// The identifiers of the applications inside, in the order the user
    /// arranged them.
    var appIDs: [String]

    init(id: String = UUID().uuidString, name: String, appIDs: [String] = []) {
        self.id = id
        self.name = name
        self.appIDs = appIDs
    }
}

/// Everything the user arranged by hand: the folders, the order of the
/// entries on the root page and the pages the launcher was left on.
///
/// The order is stored as a list of entry identifiers. Entries that are not
/// listed keep the order of the catalogue — an application that was never
/// dragged does not need an entry of its own.
struct LauncherLayout: Codable, Equatable {

    /// The folders of the user.
    var folders: [LauncherFolder] = []

    /// The order of the entries on the root page. An entry is either an
    /// application (app:<id>) or a folder (folder:<id>).
    var rootOrder: [String] = []

    /// The page the root page was left on.
    var rootPage: Int = 0

    /// The page every folder was left on, by folder identifier.
    var folderPages: [String: Int] = [:]

    /// The folder the launcher was last open in. nil means the root page.
    var lastFolderID: String?

    static let `default` = LauncherLayout()

    // MARK: - Entry identifiers

    /// The identifier of an application inside the layout.
    static func appEntryID(_ appID: String) -> String { "app:" + appID }

    /// The identifier of a folder inside the layout.
    static func folderEntryID(_ folderID: String) -> String { "folder:" + folderID }

    /// The application identifier of an entry, if the entry is an
    /// application.
    static func appID(ofEntry entry: String) -> String? {
        guard entry.hasPrefix("app:") else { return nil }
        return String(entry.dropFirst(4))
    }

    /// The folder identifier of an entry, if the entry is a folder.
    static func folderID(ofEntry entry: String) -> String? {
        guard entry.hasPrefix("folder:") else { return nil }
        return String(entry.dropFirst(7))
    }

    // MARK: - Folders

    func folder(id: String) -> LauncherFolder? {
        folders.first { $0.id == id }
    }

    /// The identifiers of all applications that live inside a folder.
    var folderedAppIDs: Set<String> {
        Set(folders.flatMap { $0.appIDs })
    }

    /// The page a view was left on.
    ///
    /// Every view remembers its own page: the root page and every folder
    /// keep the page they were on, so coming back to a folder returns to
    /// the same spot inside it.
    func page(forFolder folderID: String?) -> Int {
        guard let folderID else { return rootPage }
        return folderPages[folderID] ?? 0
    }

    mutating func setPage(_ page: Int, forFolder folderID: String?) {
        if let folderID {
            folderPages[folderID] = max(0, page)
        } else {
            rootPage = max(0, page)
        }
    }
}

extension LauncherLayout {

    /// The layout is decoded leniently: a key that is missing keeps its
    /// default, so a layout that was written by an older version still
    /// loads.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        folders = try container.decodeIfPresent([LauncherFolder].self, forKey: .folders) ?? []
        rootOrder = try container.decodeIfPresent([String].self, forKey: .rootOrder) ?? []
        rootPage = try container.decodeIfPresent(Int.self, forKey: .rootPage) ?? 0
        folderPages = try container.decodeIfPresent([String: Int].self, forKey: .folderPages) ?? [:]
        lastFolderID = try container.decodeIfPresent(String.self, forKey: .lastFolderID)
    }
}

/// Keeps the layout the user arranged in the user defaults, so it survives
/// a restart — the same place the settings live in.
final class LayoutStore {

    static let shared = LayoutStore()

    /// The place the layout lives. The self test uses its own defaults, so a
    /// test run never touches the arrangement of the user.
    private static var defaultsProvider: UserDefaults = .standard

    /// Moves the layout of the test into its own defaults domain.
    static func useToolDefaults() {
        defaultsProvider = UserDefaults(suiteName: SettingsStore.toolDomain) ?? .standard
    }

    private let defaults: UserDefaults
    private let key = "launcher.layout"

    private(set) var layout: LauncherLayout {
        didSet {
            guard layout != oldValue else { return }
            save()
        }
    }

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults ?? LayoutStore.defaultsProvider
        if let data = self.defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode(LauncherLayout.self, from: data) {
            layout = decoded
        } else {
            layout = .default
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(layout) else { return }
        defaults.set(data, forKey: key)
    }

    /// Whether the arrangement is written into the defaults.
    var isPersisted: Bool { defaults.data(forKey: key) != nil }

    func update(_ mutate: (inout LauncherLayout) -> Void) {
        var copy = layout
        mutate(&copy)
        layout = copy
    }

    /// Throws the arrangement of the user away — the applications are back
    /// in the order of the catalogue and every folder is gone.
    func reset() {
        layout = .default
    }
}

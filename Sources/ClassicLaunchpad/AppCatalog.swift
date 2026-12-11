import AppKit
import CoreSpotlight
import CoreGraphics

/// One launchable application.
final class AppItem: NSObject {
    let url: URL
    let name: String
    let bundleID: String

    /// The identifier the layout uses to remember an application: the bundle
    /// identifier, or the path of the bundle when it has none.
    var stableID: String { bundleID.isEmpty ? url.path : bundleID }

    /// Lazily loaded, cached system icon.
    private(set) var icon: NSImage?
    private var iconRequested = false
    /// The icon that arrived in the background. It is written on a worker
    /// thread and read on the main thread, so it needs a lock — otherwise the
    /// strong reference can be released twice.
    private let pendingLock = NSLock()
    private var pendingIcon: NSImage?

    init(url: URL, name: String, bundleID: String) {
        self.url = url
        self.name = name
        self.bundleID = bundleID
        super.init()
    }

    /// Takes over the icon that was loaded in the background.
    fileprivate func applyPendingIcon() {
        pendingLock.lock()
        let image = pendingIcon
        pendingIcon = nil
        pendingLock.unlock()
        guard let image else { return }
        icon = image
    }

    /// Hands the icon over from the worker thread.
    fileprivate func setPendingIcon(_ image: NSImage) {
        pendingLock.lock()
        pendingIcon = image
        pendingLock.unlock()
    }

    /// Asks for the real system icon of the app bundle. Cheap to call often:
    /// the actual work happens off the main thread, the image is cached.
    func loadIconIfNeeded() {
        guard !iconRequested else { return }
        iconRequested = true
        let path = url.path
        let bundleID = self.bundleID
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // The cached PNG is a plain decode and therefore much faster than
            // asking the icon services for the icon again.
            var image: NSImage?
            if !LaunchEnvironment.isLegacy {
                image = IconCache.load(for: self?.url ?? URL(fileURLWithPath: path),
                                       bundleID: bundleID)
            }
            if image == nil {
                let fresh = NSWorkspace.shared.icon(forFile: path)
                if !LaunchEnvironment.isLegacy, let self {
                    IconCache.store(fresh, for: self.url, bundleID: bundleID)
                }
                image = fresh
            }
            let resolved = image!
            guard let self else { return }
            if LaunchEnvironment.isLegacy {
                // Old behaviour: one trip to the main queue per icon.
                DispatchQueue.main.async {
                    self.icon = image
                    NotificationCenter.default.post(name: .appIconDidLoad, object: self)
                }
                return
            }
            // The icon is handed over in a batch: one trip to the main
            // queue for all icons instead of one per icon.
            self.setPendingIcon(resolved)
            IconUpdateCoalescer.shared.schedule(self)
        }
    }
}

extension Notification.Name {
    static let appIconDidLoad = Notification.Name("ClassicLaunchpad.appIconDidLoad")
}

/// Collects the icon arrivals of one run loop pass into a single trip to
/// the main queue and a single redraw of the grid.
final class IconUpdateCoalescer {

    static let shared = IconUpdateCoalescer()

    private var scheduled = false
    private let lock = NSLock()

    func schedule(_ item: AppItem) {
        lock.lock()
        pending.append(item)
        let alreadyScheduled = scheduled
        scheduled = true
        lock.unlock()

        guard !alreadyScheduled else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.scheduled = false
            let items = self.pending
            self.pending.removeAll(keepingCapacity: true)
            self.lock.unlock()
            for item in items { item.applyPendingIcon() }
            NotificationCenter.default.post(name: .appIconDidLoad, object: nil)
        }
    }

    private var pending: [AppItem] = []
}

/// Discovers the applications installed on this Mac.
enum AppCatalog {

    /// Directories that are scanned directly. These are the standard macOS
    /// application locations.
    static let primaryDirectories: [URL] = [
        URL(fileURLWithPath: "/Applications", isDirectory: true),
        URL(fileURLWithPath: "/System/Applications", isDirectory: true),
        URL(fileURLWithPath: NSHomeDirectory() + "/Applications", isDirectory: true),
        URL(fileURLWithPath: "/System/Library/CoreServices/Applications", isDirectory: true),
        URL(fileURLWithPath: "/Library/Application Support/Applications", isDirectory: true)
    ]

    /// Loads the application list.
    ///
    /// The callback is invoked twice: first with the list from the cache —
    /// which is available within a few milliseconds — and later with the
    /// freshly scanned list. Everything happens off the main thread, so the
    /// launcher can show its window immediately.
    ///
    /// `spotlightEnabled` decides whether the system application index is
    /// consulted in addition to the local directories.
    static func load(spotlightEnabled: Bool, completion: @escaping ([AppItem], Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            if !LaunchEnvironment.isLegacy {
                let cached = CatalogCache.load()
                if !cached.isEmpty {
                    DispatchQueue.main.async { completion(cached, true) }
                }
            }

            var items = scanDirectories()
            if spotlightEnabled {
                items = merge(items, merge(spotlightApplications(),
                                           launchServicesApplications()))
            }
            if !LaunchEnvironment.isLegacy {
                CatalogCache.save(items)
            }
            DispatchQueue.main.async { completion(items, false) }
        }
    }

    /// Compares the list with and without the system application index.
    /// Used to show what the Spotlight integration adds.
    static func catalogDifference() -> (withIndex: [AppItem], onlyWithIndex: [AppItem]) {
        let withIndex = scanNow(spotlightEnabled: true)
        let without = scanNow(spotlightEnabled: false)
        let withoutIDs = Set(without.map { $0.bundleID })
        let onlyWithIndex = withIndex.filter { !withoutIDs.contains($0.bundleID) }
        return (withIndex, onlyWithIndex)
    }

    /// Synchronous variant, used by the tests and the diagnostics.
    static func scanNow(spotlightEnabled: Bool = true) -> [AppItem] {
        let indexed = spotlightEnabled
            ? merge(spotlightApplications(), launchServicesApplications()) : []
        let items = merge(scanDirectories(), indexed)
        CatalogCache.save(items)
        return items
    }

    // MARK: - Directory scanning

    private static func scanDirectories() -> [AppItem] {
        var found: [AppItem] = []
        var seenPaths = Set<String>()

        var roots = primaryDirectories
        // Applications installed on mounted volumes.
        if let volumes = try? FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: "/Volumes"), includingPropertiesForKeys: nil) {
            for volume in volumes {
                roots.append(volume.appendingPathComponent("Applications", isDirectory: true))
            }
        }

        for root in roots {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for entry in entries {
                guard entry.pathExtension == "app" else {
                    // Classic Launchpad also lists apps parked in sub folders
                    // such as /Applications/Utilities.
                    if isDirectory(entry), let inner = apps(in: entry, depth: subfolderDepth) {
                        for item in inner where seenPaths.insert(item.url.path).inserted {
                            found.append(item)
                        }
                    }
                    continue
                }
                guard seenPaths.insert(entry.path).inserted else { continue }
                if let item = makeItem(from: entry) { found.append(item) }
            }
        }
        return found
    }

    private static func apps(in directory: URL, depth: Int) -> [AppItem]? {
        guard depth > 0 else { return nil }
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        var result: [AppItem] = []
        for entry in entries where entry.pathExtension == "app" {
            if let item = makeItem(from: entry) { result.append(item) }
        }
        if result.isEmpty {
            // Into the sub folders — but never into an application: the
            // helpers inside a bundle are no applications of their own.
            for entry in entries where isDirectory(entry) && entry.pathExtension != "app" {
                if let inner = apps(in: entry, depth: depth - 1) { result.append(contentsOf: inner) }
            }
        }
        return result
    }

    /// How deep the sub folders are searched.
    ///
    /// One level is not enough: /Applications/Vendor/Tool/App.app sits two
    /// levels down and the system launcher shows it as well.
    private static let subfolderDepth = 3

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    // MARK: - LaunchServices / Spotlight index

    /// Asks the system's application index (the same index LaunchServices
    /// consults) for application bundles living outside the standard folders.
    private static func spotlightApplications() -> [AppItem] {
        let scopes: [String] = [
            "/Applications",
            "/System/Applications",
            "/Users",
            "/Library",
            "/opt",
            "/usr/local",
            "/Volumes"
        ]
        guard let query = MDQueryCreate(
            nil,
            "kMDItemContentType == 'com.apple.application-bundle'" as CFString,
            nil,
            nil
        ) else { return [] }

        MDQuerySetSearchScope(query, scopes as CFArray, 0)
        MDQueryExecute(query, 0)

        var results: [AppItem] = []
        let count = MDQueryGetResultCount(query)
        if count > 0 {
            for index in 0..<min(count, 2_000) {
                guard let raw = MDQueryGetResultAtIndex(query, index) else { continue }
                let item = unsafeBitCast(raw, to: MDItem.self)
                guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String else { continue }
                let url = URL(fileURLWithPath: path)
                guard url.pathExtension == "app" else { continue }
                guard FileManager.default.fileExists(atPath: path) else { continue }
                if let app = makeItem(from: url) { results.append(app) }
            }
        }
        MDQueryStop(query)
        return results
    }

    /// Applications that LaunchServices knows about because they are
    /// registered for a URL scheme — browsers, players and helper tools that
    /// live outside the standard folders.
    private static func launchServicesApplications() -> [AppItem] {
        let schemes = ["http", "https", "ftp", "mailto", "file", "tel", "ssh", "sftp",
                       "facetime", "news", "nntp", "rtsp", "magnet", "xmpp"]
        var urls = Set<URL>()
        for scheme in schemes {
            guard let handlers = LSCopyAllHandlersForURLScheme(scheme as CFString)?
                    .takeRetainedValue() as? [String] else { continue }
            for handler in handlers {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: handler) {
                    urls.insert(url)
                }
            }
        }
        return urls.compactMap { url in
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return makeItem(from: url)
        }
    }

    // MARK: - Merging & metadata

    private static func merge(_ primary: [AppItem], _ extra: [AppItem]) -> [AppItem] {
        var byBundleID: [String: AppItem] = [:]
        var order: [String] = []

        for item in primary + extra {
            let key = item.bundleID.isEmpty ? item.url.path : item.bundleID
            if let existing = byBundleID[key] {
                // Prefer the copy that lives in a standard location.
                if score(item.url) < score(existing.url) {
                    byBundleID[key] = item
                }
            } else {
                byBundleID[key] = item
                order.append(key)
            }
        }

        return order.compactMap { byBundleID[$0] }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Lower is better: standard locations win over exotic ones.
    private static func score(_ url: URL) -> Int {
        let path = url.path
        if path.hasPrefix("/Applications/") { return 0 }
        if path.hasPrefix("/System/Applications/") { return 1 }
        if path.hasPrefix("/System/Library/CoreServices/Applications/") { return 2 }
        if path.hasPrefix(NSHomeDirectory() + "/Applications/") { return 3 }
        return 4
    }

    /// Builds an item from an .app bundle, reading its name and its
    /// identifier.
    ///
    /// A menu bar application (LSUIElement) is an application like any
    /// other — the system launcher shows V2rayU, ClashX, OneDrive and the
    /// other menu bar apps, so this launcher shows them as well. What is
    /// dropped are the folders that carry the name .app but are no
    /// application at all: some tools ship one without an Info.plist.
    private static func makeItem(from url: URL) -> AppItem? {
        // Only a bundle with an Info.plist inside Contents is an
        // application. The system launcher does not show the others
        // either.
        let infoURL = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let info = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] else {
            return nil
        }

        // The name of the folder is the name the system shows — the Finder
        // writes it in the same way. An application that carries a name of
        // its own in the language of the user wins over it.
        let folderName = url.deletingPathExtension().lastPathComponent
        let strings = localizedStrings(in: url)
        let name = firstNotEmpty([
            strings["CFBundleDisplayName"] as? String,
            strings["CFBundleName"] as? String,
            folderName,
            info["CFBundleDisplayName"] as? String,
            info["CFBundleName"] as? String
        ])
        guard !name.isEmpty else { return nil }

        // The identifier can be empty as well — the path of the bundle is
        // then the only thing that tells it apart from the others.
        let bundleID = firstNotEmpty([info["CFBundleIdentifier"] as? String, url.path])
        return AppItem(url: url, name: name, bundleID: bundleID)
    }

    /// The strings of the bundle in the language of the user.
    ///
    /// The name of an application is often translated — the system launcher
    /// shows the translated one.
    private static func localizedStrings(in url: URL) -> [String: Any] {
        let resources = url.appendingPathComponent("Contents/Resources")
        for language in preferredLanguages {
            let file = resources.appendingPathComponent("\(language).lproj/InfoPlist.strings")
            guard let data = try? Data(contentsOf: file),
                  let strings = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] else {
                continue
            }
            return strings
        }
        return [:]
    }

    /// The languages of the user, most preferred first.
    ///
    /// "zh-Hans-CN" also opens "zh-Hans", "zh_Hans" and "zh_CN" — an
    /// application that only carries one of them is used as well.
    private static var preferredLanguages: [String] {
        let defaults = UserDefaults.standard
        let languages = defaults.stringArray(forKey: "AppleLanguages") ?? Locale.preferredLanguages
        var result: [String] = []
        for language in languages {
            let parts = language.split(separator: "-")
            let base = String(parts[0])
            result.append(language)
            if parts.count >= 2 {
                result.append("\(base)-\(parts[1])")
                result.append("\(base)_\(parts[1])")
                if parts.count >= 3 {
                    let region = parts[2].replacingOccurrences(of: "-", with: "_")
                    result.append("\(base)_\(region)")
                    result.append("\(base)-\(parts[1])_\(region)")
                }
            }
            result.append(base)
        }
        return result
    }

    /// The first of the strings that carries something.
    private static func firstNotEmpty(_ candidates: [String?]) -> String {
        for candidate in candidates {
            guard let candidate else { continue }
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return ""
    }
}

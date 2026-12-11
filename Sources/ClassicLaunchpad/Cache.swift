import AppKit
import CryptoKit
import Foundation

/// Where the launcher keeps its caches.
enum LauncherCache {

    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        let directory = base.appendingPathComponent("com.zealot.classiclaunchpad", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static var iconDirectory: URL {
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("com.zealot.classiclaunchpad/icons", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}

/// Caches the rendered application icons as PNG files.
///
/// `NSWorkspace.icon(forFile:)` is slow — it talks to the icon services. Once
/// an icon has been rendered once it is stored on disk and can be read back
/// with a plain PNG decode, which is what makes the launcher start fast.
enum IconCache {

    /// Edge length of the cached icon in pixels.
    private static let pixelSize: CGFloat = 256

    /// Version of the cache format. It is part of the file name, so icons
    /// that were cached with the old, upscaled bitmap are not reused.
    private static let formatVersion = "2"

    /// File name of the cached icon of an application.
    static func fileURL(for url: URL, bundleID: String) -> URL {
        var key = bundleID + "|v" + formatVersion
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
           let modified = attributes[.modificationDate] as? Date {
            key += "|" + String(Int(modified.timeIntervalSince1970))
        }
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return LauncherCache.iconDirectory.appendingPathComponent(digest + ".png")
    }

    /// Reads a cached icon, if there is one.
    static func load(for url: URL, bundleID: String) -> NSImage? {
        let file = fileURL(for: url, bundleID: bundleID)
        guard let data = try? Data(contentsOf: file), !data.isEmpty else { return nil }
        return NSImage(data: data)
    }

    /// Stores an icon in the cache. Meant to be called off the main thread.
    static func store(_ image: NSImage, for url: URL, bundleID: String) {
        guard let scaled = scale(image, to: pixelSize),
              let data = scaled.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: data),
              let png = bitmap.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: fileURL(for: url, bundleID: bundleID), options: .atomic)
    }

    /// Scales an image into a square bitmap of the given pixel size.
    ///
    /// The bitmap comes from the **largest** representation the icon
    /// offers. Asking an `NSImage` for a `CGImage` without a proposed
    /// rectangle returns its tiny natural bitmap — the menu icon size of
    /// 32 points, that is 64 pixels — and blowing that up turns every icon
    /// into a blurry mosaic. The system icon carries representations of up
    /// to 2048 pixels, and those are the ones that have to be used.
    private static func scale(_ image: NSImage, to size: CGFloat) -> NSImage? {
        guard let source = largestCGImage(image),
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
                                            pixelsWide: Int(size),
                                            pixelsHigh: Int(size),
                                            bitsPerSample: 8,
                                            samplesPerPixel: 4,
                                            hasAlpha: true,
                                            isPlanar: false,
                                            colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0,
                                            bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.clear.setFill()
        NSRect(x: 0, y: 0, width: size, height: size).fill()
        let cgContext = context.cgContext
        cgContext.interpolationQuality = .high
        cgContext.draw(source, in: NSRect(x: 0, y: 0, width: size, height: size))
        NSGraphicsContext.restoreGraphicsState()

        guard let cgImage = bitmap.cgImage else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: size, height: size))
    }

    /// The bitmap of the largest representation of an image.
    private static func largestCGImage(_ image: NSImage) -> CGImage? {
        if let best = image.representations
            .filter({ $0.pixelsWide > 0 })
            .max(by: { $0.pixelsWide < $1.pixelsWide }),
           let cgImage = best.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return cgImage
        }
        // No bitmap representation — ask for a large one explicitly.
        var proposed = CGRect(origin: .zero, size: NSSize(width: 1024, height: 1024))
        return image.cgImage(forProposedRect: &proposed, context: nil, hints: nil)
    }
}

/// Caches the list of installed applications, so the launcher can show its
/// grid immediately instead of waiting for the file system scan.
enum CatalogCache {

    private struct Entry: Codable {
        let url: String
        let name: String
        let bundleID: String
    }

    private static var fileURL: URL {
        LauncherCache.supportDirectory.appendingPathComponent("catalog.json")
    }

    /// Reads the cached application list. Entries whose bundle disappeared
    /// are dropped.
    static func load() -> [AppItem] {
        guard let data = try? Data(contentsOf: fileURL),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }

        var items: [AppItem] = []
        for entry in entries {
            let url = URL(fileURLWithPath: entry.url)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            items.append(AppItem(url: url, name: entry.name, bundleID: entry.bundleID))
        }
        if items.count != entries.count {
            NSLog("ClassicLaunchpad: catalog cache: \(entries.count) entries, \(items.count) still on disk")
        }
        return items
    }

    /// Writes the current application list to the cache.
    static func save(_ items: [AppItem]) {
        let entries = items.map { Entry(url: $0.url.path, name: $0.name, bundleID: $0.bundleID) }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

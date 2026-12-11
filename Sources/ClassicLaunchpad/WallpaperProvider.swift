import AppKit
import CoreImage
import CoreGraphics
import ImageIO

/// Provides the blurred, cover-fitted desktop picture used as the launcher's
/// background — the same idea as the classic Launchpad: your wallpaper,
/// enlarged and blurred, instead of a flat colour.
enum WallpaperProvider {

    private static let indexPlistPath =
        NSHomeDirectory() + "/Library/Application Support/com.apple.wallpaper/Store/Index.plist"

    /// All wallpaper work runs on this queue. The caches below are plain
    /// Swift containers, so two threads rendering at the same time would
    /// corrupt them — and the launcher does render in the background both at
    /// start up and every time the window appears.
    private static let queue = DispatchQueue(label: "com.zealot.classiclaunchpad.wallpaper",
                                              qos: .userInitiated)

    private static var indexCache: [String: Any]?
    private static var renderedCache: [String: NSImage] = [:]

    // MARK: - Public API

    /// Renders the background for a screen. The work happens on the
    /// wallpaper queue, the result is handed back on the main thread.
    static func background(for screen: NSScreen, completion: @escaping (NSImage?) -> Void) {
        queue.async {
            let image = renderBackground(for: screen)
            DispatchQueue.main.async { completion(image) }
        }
    }

    /// Renders the background for a screen. Safe to call from the main thread
    /// but it does real work; the caller should run it off the main thread.
    private static func renderBackground(for screen: NSScreen) -> NSImage? {
        let key = screen.displayIDKey
        if let cached = renderedCache[key] { return cached }

        guard let wallpaper = wallpaperImage(for: screen) else { return nil }
        guard let image = blurred(wallpaper: wallpaper, for: screen) else { return nil }
        renderedCache[key] = image
        return image
    }

    /// The raw current desktop picture of a screen.
    static func wallpaperImage(for screen: NSScreen) -> CGImage? {
        if let url = wallpaperURL(for: screen) {
            NSLog("ClassicLaunchpad: wallpaper \(url.lastPathComponent) (\(url.path))")
            if let image = loadImage(at: url) {
                return image
            }
        }
        // Last resort: the shipped default desktop picture.
        let fallback = URL(fileURLWithPath: "/System/Library/CoreServices/DefaultDesktop.heic")
        return loadImage(at: fallback)
    }

    // MARK: - Locating the current wallpaper

    private static func wallpaperURL(for screen: NSScreen) -> URL? {
        let index = loadIndex()
        guard !index.isEmpty else { return nil }

        let uuid = displayUUID(for: screen)

        // Candidate locations, most specific first.
        var candidates: [[String: Any]] = []
        if let uuid, let displays = index["Displays"] as? [String: Any] {
            for key in [uuid, uuid.replacingOccurrences(of: "-", with: "")] {
                if let display = displays[key] as? [String: Any] { candidates.append(display) }
            }
        }
        if let systemDefault = index["SystemDefault"] as? [String: Any] {
            candidates.append(systemDefault)
        }
        if let spaces = index["Spaces"] as? [String: Any] {
            for (_, value) in spaces {
                if let space = value as? [String: Any] {
                    candidates.append(space)
                    if let nested = space["Displays"] as? [String: Any] {
                        for (_, display) in nested {
                            if let display = display as? [String: Any] { candidates.append(display) }
                        }
                    }
                }
            }
        }
        if let all = index["AllSpacesAndDisplays"] as? [String: Any] {
            candidates.append(all)
        }

        for candidate in candidates {
            if let url = wallpaperURL(in: candidate) { return url }
        }
        return nil
    }

    /// The picture reference of a wallpaper choice: "relative" first, then
    /// "absolute".
    private static func wallpaperURL(from entry: [String: Any]) -> URL? {
        for key in ["relative", "absolute"] {
            if let value = entry[key] as? String,
               let url = wallpaperURL(fromPath: value) {
                return url
            }
        }
        return nil
    }

    /// Turns a path or a file URL into a URL of an existing file.
    ///
    /// The store writes the path percent encoded ("Application%20Support"),
    /// so it has to be decoded before the file can be found.
    private static func wallpaperURL(fromPath value: String) -> URL? {
        let url: URL?
        if value.hasPrefix("/") {
            url = URL(fileURLWithPath: value)
        } else {
            url = URL(string: value)
            guard let url, url.isFileURL else { return nil }
        }
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Digs the image reference out of one wallpaper store entry.
    private static func wallpaperURL(in entry: [String: Any]) -> URL? {
        // An entry may hold the wallpaper directly ("Desktop") or nest it
        // below a "Default" key (per-space entries).
        var scopes: [[String: Any]] = []
        if let desktop = entry["Desktop"] as? [String: Any] { scopes.append(desktop) }
        if let standard = entry["Default"] as? [String: Any],
           let desktop = standard["Desktop"] as? [String: Any] { scopes.append(desktop) }

        for scope in scopes {
            guard let content = scope["Content"] as? [String: Any],
                  let choices = content["Choices"] as? [[String: Any]] else { continue }

            for choice in choices {
                // Plain image choice: the file path is stored in the choice
                // configuration as a "url" entry.
                if let config = choice["Configuration"] as? Data,
                   let decoded = try? PropertyListSerialization.propertyList(
                        from: config, options: [], format: nil) as? [String: Any] {
                    // Current systems store the picture reference as a
                    // dictionary ("relative" / "absolute"), older ones use a
                    // plain string. Both have to be handled, otherwise the
                    // launcher silently falls back to the system default
                    // wallpaper.
                    if let entry = decoded["url"] as? [String: Any] {
                        if let url = wallpaperURL(from: entry) { return url }
                    } else if let urlString = decoded["url"] as? String {
                        if let url = wallpaperURL(fromPath: urlString) { return url }
                    }
                    if let path = decoded["imageFile"] as? String {
                        let candidate = URL(fileURLWithPath: path)
                        if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
                    }
                }
                // Bundled wallpaper files.
                if let files = choice["Files"] as? [String], let first = files.first {
                    let candidate = URL(fileURLWithPath: first)
                    if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
                }
            }
        }
        return nil
    }

    private static func loadIndex() -> [String: Any] {
        if let cached = indexCache { return cached }
        guard let data = FileManager.default.contents(atPath: indexPlistPath),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data, options: [], format: nil) as? [String: Any] else {
            indexCache = [:]
            return [:]
        }
        indexCache = plist
        return plist
    }

    private static func displayUUID(for screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[
            NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        guard let rawUUID = CGDisplayCreateUUIDFromDisplayID(number.uint32Value) else { return nil }
        let uuid = rawUUID.takeRetainedValue()
        return CFUUIDCreateString(nil, uuid) as String
    }

    private static func loadImage(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    // MARK: - Blurring

    /// Enlarges the wallpaper to cover the screen, blurs it and darkens it
    /// slightly — the classic Launchpad backdrop.
    ///
    /// The blur is done on a small copy and scaled up afterwards: the result
    /// is blurred anyway, and a 90 point Gaussian blur over six million
    /// pixels would cost more than a tenth of a second.
    private static func blurred(wallpaper: CGImage, for screen: NSScreen) -> NSImage? {
        let scale = screen.backingScaleFactor
        let targetWidth = screen.frame.width * scale
        let targetHeight = screen.frame.height * scale
        guard targetWidth > 0, targetHeight > 0 else { return nil }

        // Core Image's origin is bottom-left while the first row of a CGImage
        // is its top row, so the image is flipped back here.
        var image = CIImage(cgImage: wallpaper)
        image = image.transformed(by: CGAffineTransform(translationX: 0,
                                                         y: CGFloat(wallpaper.height))
                                        .scaledBy(x: 1, y: -1))

        // Scale the wallpaper so that it covers the screen, then centre it.
        let factor = max(targetWidth / image.extent.width, targetHeight / image.extent.height)
        image = image.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
        let offsetX = (targetWidth - image.extent.width) / 2 - image.extent.origin.x
        let offsetY = (targetHeight - image.extent.height) / 2 - image.extent.origin.y
        image = image.transformed(by: CGAffineTransform(translationX: offsetX, y: offsetY))

        // Work on a small copy: the wallpaper is blurred so much that the
        // difference is not visible.
        let downscale = LaunchEnvironment.isLegacy ? 1.0 : 6.0
        let small = image.transformed(by: CGAffineTransform(scaleX: 1 / downscale,
                                                             y: 1 / downscale))
        let smallTarget = CGRect(x: 0, y: 0,
                                 width: targetWidth / downscale,
                                 height: targetHeight / downscale)

        let blurred = small
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 46.0 * scale / downscale])
            .cropped(to: smallTarget)

        // Darken a touch so white labels stay readable.
        let overlay = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.32))
            .cropped(to: smallTarget)
        let composed = overlay.composited(over: blurred).cropped(to: smallTarget)

        let context = CIContext(options: nil)

        // Scale the small, blurred image up to the size of the display in the
        // background. Doing it here means the view can blit the background
        // one to one instead of resampling six million pixels on the main
        // thread every time the window appears.
        let upscaled = composed.transformed(by: CGAffineTransform(scaleX: downscale,
                                                                   y: downscale))
        let fullTarget = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
        guard let cgImage = context.createCGImage(upscaled, from: fullTarget) else { return nil }
        return NSImage(cgImage: cgImage,
                       size: NSSize(width: targetWidth / scale, height: targetHeight / scale))
    }

    private static func aspectFill(_ image: CGRect, in target: CGRect) -> CGRect {
        guard image.width > 0, image.height > 0 else { return target }
        let scale = max(target.width / image.width, target.height / image.height)
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        return CGRect(x: target.midX - size.width / 2,
                      y: target.midY - size.height / 2,
                      width: size.width,
                      height: size.height)
    }
}

extension NSScreen {
    /// Stable identifier for the screen, used as a cache key.
    var displayIDKey: String {
        let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return "screen-\(number?.intValue ?? 0)"
    }
}

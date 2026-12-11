import Foundation

/// Switches that make it possible to measure the old behaviour with the
/// very same build and the very same benchmark:
///
/// `LP_LEGACY=1` switches off the application list cache, the icon cache,
/// the lazy icon loading, the batched icon delivery and the cheap wallpaper
/// blur — i.e. it reproduces the behaviour before the start up
/// optimisations.
enum LaunchEnvironment {

    static var isLegacy: Bool {
        ProcessInfo.processInfo.environment["LP_LEGACY"] == "1"
    }
}

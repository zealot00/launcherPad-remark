import AppKit

// The clock starts as early as possible so the benchmark measures the real
// start up cost.
StartupClock.processStart = ProcessInfo.processInfo.systemUptime

// Classic Launchpad — a native macOS launcher that reproduces the classic
// (macOS 11/12 era) Launchpad, as an alternative to the macOS 27 redesign.
//
// Entry point. The app runs as an accessory (menu-bar resident) application:
//   * menu bar item  -> click to toggle the launcher
//   * global hotkey  -> Option + Space (registered through Carbon, which
//                       needs no accessibility / screen recording permission)
//   * --show         -> show the launcher immediately (debug / screenshot)
//   * --screenshot <path> -> show, render the window to a PNG, then quit

let arguments = CommandLine.arguments
let screenshotPath: String? = {
    guard let idx = arguments.firstIndex(of: "--screenshot"), idx + 1 < arguments.count else { return nil }
    return arguments[idx + 1]
}()
let showImmediately = arguments.contains("--show")
let showPreferences = arguments.contains("--preferences")
let catalogDiff = arguments.contains("--catalog-diff")
let preferencesScreenshotPath: String? = {
    guard let idx = arguments.firstIndex(of: "--preferences-screenshot"), idx + 1 < arguments.count else { return nil }
    return arguments[idx + 1]
}()
let runSelfTest = arguments.contains("--selftest")
let benchmarkRepeats: Int? = {
    guard arguments.contains("--benchmark") else { return nil }
    if let idx = arguments.firstIndex(of: "--benchmark"), idx + 1 < arguments.count,
       let value = Int(arguments[idx + 1]) { return value }
    return 3
}()
let screenshotQuery: String = {
    guard let idx = arguments.firstIndex(of: "--query"), idx + 1 < arguments.count else { return "" }
    return arguments[idx + 1]
}()
let screenshotPage: Int = {
    guard let idx = arguments.firstIndex(of: "--page"), idx + 1 < arguments.count else { return 0 }
    return Int(arguments[idx + 1]) ?? 0
}()
let reportPath: String? = {
    guard let idx = arguments.firstIndex(of: "--report"), idx + 1 < arguments.count else { return nil }
    return arguments[idx + 1]
}()
/// Writes a settings JSON into the user defaults and quits — used to prove
/// that the settings survive a restart.
let setSettingsJSON: String? = {
    guard let idx = arguments.firstIndex(of: "--set-settings"), idx + 1 < arguments.count else { return nil }
    return arguments[idx + 1]
}()
/// Writes a layout JSON into the user defaults and quits — used to prove
/// that the arrangement of the user survives a restart.
let setLayoutJSON: String? = {
    guard let idx = arguments.firstIndex(of: "--set-layout"), idx + 1 < arguments.count else { return nil }
    return arguments[idx + 1]
}()
/// Prints the settings that were read from the user defaults and the grid
/// they produce.
let printSettings = arguments.contains("--print-settings")
/// Prints the applications the launcher found: name, bundle identifier and
/// path — one per line. Used to compare the list with the system one.
let printCatalog = arguments.contains("--print-catalog")
/// Prints the state of the launcher window after the start. It does not
/// change the start behaviour — the launcher still opens right away.
let probeWindow = arguments.contains("--probe-window")
/// Checks that the launcher appears when the application is reopened from
/// the Dock.
let reopenTest = arguments.contains("--reopen-test")
let reopenTestPath: String = {
    guard let idx = arguments.firstIndex(of: "--reopen-test"), idx + 1 < arguments.count else {
        return "/tmp/reopen_test.log"
    }
    let next = arguments[idx + 1]
    return next.hasPrefix("--") ? "/tmp/reopen_test.log" : next
}()
let probeWindowPath: String = {
    guard let idx = arguments.firstIndex(of: "--probe-window"), idx + 1 < arguments.count else {
        return "/tmp/lp_probe.log"
    }
    let next = arguments[idx + 1]
    return next.hasPrefix("--") ? "/tmp/lp_probe.log" : next
}()
/// Drives the menu bar item with real mouse events and writes the report
/// into the file that follows the flag.
let statusItemTest = arguments.contains("--statusitem-test")
let statusItemTestPath: String? = {
    guard let idx = arguments.firstIndex(of: "--statusitem-test"), idx + 1 < arguments.count else {
        return "/tmp/statusitem_test.log"
    }
    let next = arguments[idx + 1]
    return next.hasPrefix("--") ? "/tmp/statusitem_test.log" : next
}()

// The self test works on its own defaults — the settings and the
// arrangement of the user stay untouched.
if runSelfTest {
    SettingsStore.useToolDefaults()
    LayoutStore.useToolDefaults()
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)

// A plain start — the way the app is opened by double clicking — shows the
// launcher right away. The command line modes drive the app themselves.
let toolMode = runSelfTest || benchmarkRepeats != nil || catalogDiff || showPreferences
    || preferencesScreenshotPath != nil || printSettings || setSettingsJSON != nil || statusItemTest
    || reopenTest || screenshotPath != nil || setLayoutJSON != nil || printCatalog
delegate.toolMode = toolMode
delegate.launchImmediately = showImmediately || screenshotPath != nil || !toolMode
delegate.screenshotPath = screenshotPath
delegate.runSelfTest = runSelfTest
delegate.benchmarkRepeats = benchmarkRepeats
delegate.screenshotQuery = screenshotQuery
delegate.screenshotPage = screenshotPage
delegate.showPreferences = showPreferences
delegate.catalogDiff = catalogDiff
delegate.preferencesScreenshotPath = preferencesScreenshotPath
delegate.setSettingsJSON = setSettingsJSON
delegate.setLayoutJSON = setLayoutJSON
delegate.printCatalog = printCatalog
delegate.printSettings = printSettings
delegate.statusItemTest = statusItemTest
delegate.statusItemTestPath = statusItemTestPath
delegate.probeWindow = probeWindow
delegate.probeWindowPath = probeWindowPath
delegate.reopenTest = reopenTest
delegate.reopenTestPath = reopenTestPath
SelfTest.reportPath = reportPath

application.run()

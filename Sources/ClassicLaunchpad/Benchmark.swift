import AppKit
import Foundation

/// Measures how long the launcher needs until it is usable: process start ->
/// window on screen -> first page painted with its icons.
enum StartupClock {

    /// Set as early as possible, in `main.swift`. It is a `var` on purpose:
    /// a `static let` would be initialised lazily and the compiler is free
    /// to drop the first access.
    static var processStart = ProcessInfo.processInfo.systemUptime

    private static var marks: [(label: String, at: TimeInterval)] = []
    private static let lock = NSLock()

    static func mark(_ label: String) {
        lock.lock()
        let delta = ProcessInfo.processInfo.systemUptime - processStart
        marks.append((label, delta))
        lock.unlock()
        NSLog("ClassicLaunchpad: [timing] \(label) at \(String(format: "%.0f", delta)) ms")
    }

    static var timeline: [(label: String, at: TimeInterval)] {
        lock.lock()
        defer { lock.unlock() }
        return marks
    }

    /// Duration of the last mark, in milliseconds.
    static var lastMarkMilliseconds: Double {
        timeline.last.map { $0.at * 1000 } ?? 0
    }
}

/// Runs the launcher, measures it and exits. Used to compare the startup
/// time before and after the optimisations.
enum Benchmark {

    /// `--benchmark [repeats]`
    static func run(controller: LauncherController, repeats: Int) {
        print("== Classic Launchpad startup benchmark ==")

        // Phase 1: the launcher is opened right after the launch — how long
        // does it take until it shows its first page with real icons?
        let started = ProcessInfo.processInfo.systemUptime
        controller.show()
        controller.whenInteractive(timeout: 15) { ready in
            let elapsed = (ProcessInfo.processInfo.systemUptime - started) * 1000
            let sinceStart = (ProcessInfo.processInfo.systemUptime - StartupClock.processStart) * 1000
            print(String(format: "launch -> usable: %.0f ms (ready=%@) | since process start: %.0f ms",
                         elapsed, ready ? "yes" : "timeout", sinceStart))
            // Phase 2: the resident case — the global hot key opens the
            // launcher over and over again.
            step(controller: controller, repeats: repeats, index: 0, times: [])
        }
    }

    private static func step(controller: LauncherController,
                              repeats: Int,
                              index: Int,
                              times: [Double]) {
        let started = ProcessInfo.processInfo.systemUptime
        controller.show()
        controller.whenInteractive(timeout: 5) { ready in
            let elapsed = (ProcessInfo.processInfo.systemUptime - started) * 1000
            var collected = times
            collected.append(elapsed)
            print(String(format: "show() -> interactive: %.0f ms (ready=%@)",
                         elapsed, ready ? "yes" : "timeout"))
            if index + 1 < max(1, repeats) {
                controller.hide()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    step(controller: controller, repeats: repeats, index: index + 1, times: collected)
                }
            } else {
                if let best = collected.min() {
                    let average = collected.reduce(0, +) / Double(collected.count)
                    print(String(format: "toggle to interactive: best %.0f ms, average %.0f ms",
                                 best, average))
                }
                print("== timeline ==")
                for mark in StartupClock.timeline {
                    print(String(format: "  %@: %.0f ms", mark.label, mark.at * 1000))
                }
                print("== benchmark done ==")
                exit(0)
            }
        }
    }
}

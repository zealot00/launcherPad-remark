import AppKit
import Darwin
import Foundation

/// Makes sure that only one copy of the launcher is running.
///
/// The lock is a file that only one process can hold at the same time. A
/// second instance finds the lock taken, reads the process id of the running
/// one, wakes it up (so it shows its window) and quits itself.
final class InstanceLock {

    private var descriptor: Int32 = -1

    /// True when this process owns the lock and may install its menu bar
    /// item and its global hot key.
    private(set) var isPrimary = false

    /// The process id of the instance that holds the lock.
    private(set) var runningInstancePID: pid_t = 0

    init(bundleIdentifier: String) {
        let url = LauncherCache.supportDirectory
            .appendingPathComponent("instance-\(bundleIdentifier).lock")
        descriptor = open(url.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { return }

        if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
            isPrimary = true
            // Remember the process id for the second instance.
            ftruncate(descriptor, 0)
            let pid = String(ProcessInfo.processInfo.processIdentifier)
            pid.withCString { pointer in
                write(descriptor, pointer, strlen(pointer))
            }
            return
        }

        // Somebody else holds the lock — read its process id.
        var buffer = [CChar](repeating: 0, count: 32)
        let count = read(descriptor, &buffer, buffer.count - 1)
        if count > 0 {
            buffer[count] = 0
            let text = String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
            runningInstancePID = pid_t(text) ?? 0
        }
    }

    deinit {
        if descriptor >= 0 {
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }
    }
}

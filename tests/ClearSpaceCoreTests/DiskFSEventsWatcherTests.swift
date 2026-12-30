import Foundation
import ClearSpaceCore

private final class CollectedEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []

    func append(_ newPaths: [String]) {
        lock.lock()
        paths.append(contentsOf: newPaths)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return paths
    }

    func clear() {
        lock.lock()
        paths.removeAll()
        lock.unlock()
    }
}

enum DiskFSEventsWatcherTests {
    static func runAll(in runner: TestHarness) async {
        await runner.test("DiskFSEventsWatcher: detects create/rename, respects exclusions, and stops cleanly") {
            let fm = FileManager.default
            let base = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("clearspace-fsevents-\(UUID().uuidString)")
            let excludedDir = base.appendingPathComponent("excluded")
            try fm.createDirectory(at: excludedDir, withIntermediateDirectories: true)
            defer { try? fm.trashItem(at: base, resultingItemURL: nil) }

            let collector = CollectedEvents()
            let watcher = DiskFSEventsWatcher()
            let started = watcher.start(
                watching: [base],
                excludedPrefixes: [excludedDir.path],
                latency: 0.1
            ) { paths in
                collector.append(paths)
            }
            runner.expect(started, "FSEvents watcher should start on temporary directory")
            runner.expect(watcher.isWatching, "isWatching should be true after start")

            // Give FSEvents a brief moment to settle, then write inside excluded dir and watched dir.
            try? await Task.sleep(for: .milliseconds(150))

            let ignoredFile = excludedDir.appendingPathComponent("ignored.txt")
            try Data("ignore".utf8).write(to: ignoredFile)

            let targetFile = base.appendingPathComponent("created.txt")
            let renamedFile = base.appendingPathComponent("renamed.txt")
            try Data("hello".utf8).write(to: targetFile)
            try fm.moveItem(at: targetFile, to: renamedFile)

            // Wait up to 4 seconds for FSEvents delivery.
            var sawTarget = false
            for _ in 0..<40 {
                let events = collector.snapshot()
                if events.contains(where: { $0.contains("created.txt") || $0.contains("renamed.txt") }) {
                    sawTarget = true
                    break
                }
                try? await Task.sleep(for: .milliseconds(100))
            }

            let captured = collector.snapshot()
            runner.expect(sawTarget, "Expected FSEvents callback for created/renamed file; got \(captured)")
            runner.expect(!captured.contains(where: { $0.contains("ignored.txt") }), "Excluded prefix events must be filtered out")

            // Stop and verify no further events are delivered.
            watcher.stop()
            runner.expect(!watcher.isWatching, "isWatching should be false after stop")
            collector.clear()

            let afterStopFile = base.appendingPathComponent("after-stop.txt")
            try Data("stop".utf8).write(to: afterStopFile)
            try? await Task.sleep(for: .milliseconds(350))
            runner.expect(collector.snapshot().isEmpty, "Stopped watcher must not deliver further events")
        }
    }
}

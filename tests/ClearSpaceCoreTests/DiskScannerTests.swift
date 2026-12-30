import Foundation
import ClearSpaceCore

enum DiskScannerTests {
    static func runAll(in runner: TestHarness) async {
        await runner.test("DiskScanner: calculates sizes, skips symlink loops, sorts, and classifies junk") {
            let fixture = try createFixtureDirectory()
            let scanner = DiskScanner()
            let progressBox = CounterBox()

            let result = try await scanner.scan(rootURL: fixture) { _ in
                progressBox.increment()
            }

            runner.expect(progressBox.value >= 1, "Expected at least 1 progress update")
            runner.expect(result.rootNode.fileCount >= 5, "Expected at least 5 files")
            runner.expect(result.rootNode.allocatedSize > 0, "Expected positive allocated size")
            runner.expect(result.rootNode.logicalSize >= 81_920, "Expected logical size >= 81920")
            runner.expect(result.rootNode.reclaimableSize > 0, "Expected positive reclaimable size")

            let sizes = result.rootNode.children.map(\.allocatedSize)
            runner.expectEqual(sizes, sizes.sorted(by: >), "Children must be sorted descending")

            let appNode = result.rootNode.children.first { $0.name == "Sample.app" }
            runner.expect(appNode != nil, "Expected Sample.app node")
            runner.expectEqual(appNode?.category, .applications)

            let logNode = result.rootNode.children.first { $0.name == "app.log" }
            runner.expectEqual(logNode?.junkClassification?.category, .logsAndDiagnostics)

            let dsNode = result.rootNode.children.first { $0.name == ".DS_Store" }
            runner.expectEqual(dsNode?.junkClassification?.category, .tempAndMetadata)

            let projectNode = result.rootNode.children.first { $0.name == "project" }
            let nmNode = projectNode?.children.first { $0.name == "node_modules" }
            runner.expectEqual(nmNode?.junkClassification?.category, .developerArtifacts)
        }

        await runner.test("DiskScanner: scanning missing path throws targetDoesNotExist") {
            let scanner = DiskScanner()
            let missing = URL(fileURLWithPath: "/tmp/clearspace-does-not-exist-\(UUID().uuidString)")
            do {
                _ = try await scanner.scan(rootURL: missing)
                runner.fail("Expected targetDoesNotExist error")
            } catch DiskScannerError.targetDoesNotExist {
                // Expected
            } catch {
                runner.fail("Unexpected error: \(error)")
            }
        }

        await runner.test("DiskScanner: excludes cloud drives when enabled and respects direct root scan") {
            let fm = FileManager.default
            let root = URL(fileURLWithPath: "/tmp/clearspace-cloud-\(UUID().uuidString)")
            let googleDrive = root.appendingPathComponent("Library/CloudStorage/GoogleDrive-test")
            let mobileDocs = root.appendingPathComponent("Library/Mobile Documents")
            let dropbox = root.appendingPathComponent("Dropbox")
            let docs = root.appendingPathComponent("Documents")

            try fm.createDirectory(at: googleDrive, withIntermediateDirectories: true)
            try fm.createDirectory(at: mobileDocs, withIntermediateDirectories: true)
            try fm.createDirectory(at: dropbox, withIntermediateDirectories: true)
            try fm.createDirectory(at: docs, withIntermediateDirectories: true)

            try Data(repeating: 0x01, count: 8_192).write(to: googleDrive.appendingPathComponent("big.bin"))
            try Data(repeating: 0x02, count: 8_192).write(to: mobileDocs.appendingPathComponent("cloud.pdf"))
            try Data(repeating: 0x03, count: 8_192).write(to: dropbox.appendingPathComponent("sync.bin"))
            try Data(repeating: 0x04, count: 8_192).write(to: docs.appendingPathComponent("local.pdf"))

            let scanner = DiskScanner()

            let excluded = try await scanner.scan(rootURL: root, options: ScanOptions(excludeCloudDrives: true))
            runner.expectEqual(excluded.totalFilesScanned, 1, "Only Documents/local.pdf should be scanned")
            runner.expectEqual(excluded.excludedCloudDriveCount, 3, "All 3 cloud directories should be excluded")

            let included = try await scanner.scan(rootURL: root, options: ScanOptions(excludeCloudDrives: false))
            runner.expectEqual(included.totalFilesScanned, 4, "All 4 files should be scanned when disabled")
            runner.expectEqual(included.excludedCloudDriveCount, 0)

            let directCloud = try await scanner.scan(rootURL: dropbox, options: ScanOptions(excludeCloudDrives: true))
            runner.expectEqual(directCloud.totalFilesScanned, 1, "Scanning Dropbox directly must still scan it")
        }

        await runner.test("DiskScanner: Quick Scan maxDepth sums deeper folders accurately via POSIX") {
            let fm = FileManager.default
            let root = URL(fileURLWithPath: "/tmp/clearspace-quick-\(UUID().uuidString)")
            let deepDir = root.appendingPathComponent("a/b/c")
            try fm.createDirectory(at: deepDir, withIntermediateDirectories: true)
            try Data(repeating: 0x55, count: 32_768).write(to: deepDir.appendingPathComponent("deep.bin"))

            let scanner = DiskScanner()
            let quick = try await scanner.scan(
                rootURL: root,
                options: ScanOptions.quickScan(maxDepth: 2, excludeCloudDrives: true)
            )
            runner.expectEqual(quick.maxDepth, 2)
            let nodeA = quick.rootNode.children.first { $0.name == "a" }
            let nodeB = nodeA?.children.first { $0.name == "b" }
            runner.expect(nodeB != nil, "Expected folder b at depth 2")
            runner.expect(nodeB?.isShallowSummary == true, "Folder b should be a shallow summary")
            runner.expect(nodeB?.children.isEmpty == true, "Folder b should not materialize deeper children")
            runner.expect((nodeB?.logicalSize ?? 0) >= 32_768, "Quick Scan must still sum deep.bin logical size")
            runner.expect((nodeB?.allocatedSize ?? 0) > 0, "Quick Scan must still sum deep.bin allocated size")
            runner.expect((nodeB?.fileCount ?? 0) >= 1, "Quick Scan must still count deep.bin")

            let full = try await scanner.scan(rootURL: root, options: ScanOptions(excludeCloudDrives: true, maxDepth: nil))
            let fullB = full.rootNode.children.first { $0.name == "a" }?.children.first { $0.name == "b" }
            runner.expect(fullB?.isShallowSummary == false, "Full scan must materialize full tree")
            runner.expectEqual(fullB?.children.first?.name, "c")
        }

        await runner.test("DiskScanner: scanHotspots targets high-value unneeded folders and skips Documents") {
            let fm = FileManager.default
            let home = URL(fileURLWithPath: "/tmp/clearspace-hotspots-\(UUID().uuidString)")
            let downloads = home.appendingPathComponent("Downloads")
            let caches = home.appendingPathComponent("Library/Caches")
            let logs = home.appendingPathComponent("Library/Logs")
            let trash = home.appendingPathComponent(".Trash")
            let docs = home.appendingPathComponent("Documents")

            for dir in [downloads, caches, logs, trash, docs] {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            try Data(repeating: 0x01, count: 16_384).write(to: downloads.appendingPathComponent("big.dmg"))
            try Data(repeating: 0x02, count: 16_384).write(to: caches.appendingPathComponent("app.cache"))
            try Data(repeating: 0x03, count: 8_192).write(to: logs.appendingPathComponent("old.log"))
            try Data(repeating: 0x04, count: 8_192).write(to: trash.appendingPathComponent("old.zip"))
            try Data(repeating: 0x05, count: 65_536).write(to: docs.appendingPathComponent("private.pdf"))

            let result = try await DiskScanner().scanHotspots(homeDirectory: home.path)
            runner.expectEqual(result.rootNode.name, "Big Unneeded Hotspots")
            runner.expectEqual(result.totalFilesScanned, 4, "Should scan only hotspot folders, not Documents/private.pdf")
            runner.expectEqual(Set(result.rootNode.children.map(\.name)), Set(["Downloads", "App & System Caches", "Application Logs", "Trash"]))

            runner.expectEqual(AccessPrecheck.checkAccess(for: downloads), .accessible)
            runner.expectEqual(AccessPrecheck.checkAccess(for: home.appendingPathComponent("DoesNotExist")), .notPresent)
            let items = AccessPrecheck.inspectStandardLocations(homeDirectory: home.path)
            runner.expect(items.contains { $0.id == "downloads" && $0.status == .accessible })
        }

        await runner.test("DiskScanner: ignores junk inside .app packages and propagates cancellation (CS-04, CS-06)") {
            let fm = FileManager.default
            let root = URL(fileURLWithPath: "/tmp/clearspace-pkg-cancel-\(UUID().uuidString)")
            let appRes = root.appendingPathComponent("Test.app/Contents/Resources")
            try fm.createDirectory(at: appRes, withIntermediateDirectories: true)
            try Data(repeating: 0x01, count: 4_096).write(to: appRes.appendingPathComponent("backup.bak"))
            try Data(repeating: 0x02, count: 4_096).write(to: appRes.appendingPathComponent(".DS_Store"))

            let scan = try await DiskScanner().scan(rootURL: root)
            let appNode = scan.rootNode.children.first { $0.name == "Test.app" }
            runner.expectEqual(appNode?.reclaimableSize, 0, "Files inside .app package must not count as reclaimable junk")

            // Deterministic cancellation triggered from inside onProgress while scanning >250 entries.
            let manyDir = root.appendingPathComponent("ManyFiles")
            try fm.createDirectory(at: manyDir, withIntermediateDirectories: true)
            for idx in 0..<280 {
                try Data(repeating: 0x03, count: 64).write(to: manyDir.appendingPathComponent("file-\(idx).dat"))
            }
            let box = TaskBox()
            let outer = Task {
                let detached = Task.detached(priority: .userInitiated) {
                    try await DiskScanner().scan(rootURL: manyDir) { _ in
                        box.cancel()
                    }
                }
                box.set(detached)
                return try await withTaskCancellationHandler {
                    try await detached.value
                } onCancel: {
                    detached.cancel()
                }
            }
            do {
                _ = try await outer.value
                runner.fail("Expected CancellationError when scan is cancelled mid-progress")
            } catch is CancellationError {
                // Expected
            }
        }
    }

    private final class TaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: Task<ScanResult, Error>?
        private var cancelled = false

        func set(_ newTask: Task<ScanResult, Error>) {
            lock.lock()
            task = newTask
            let shouldCancel = cancelled
            lock.unlock()
            if shouldCancel {
                newTask.cancel()
            }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let current = task
            lock.unlock()
            current?.cancel()
        }
    }

    private static func createFixtureDirectory() throws -> URL {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/tmp/clearspace-tests-\(UUID().uuidString)")
        let docs = root.appendingPathComponent("Documents")
        let app = root.appendingPathComponent("Sample.app")
        let appContents = app.appendingPathComponent("Contents/MacOS")
        let nodeMods = root.appendingPathComponent("project/node_modules")

        try fm.createDirectory(at: docs, withIntermediateDirectories: true)
        try fm.createDirectory(at: appContents, withIntermediateDirectories: true)
        try fm.createDirectory(at: nodeMods, withIntermediateDirectories: true)

        try Data(repeating: 0x41, count: 16_384).write(to: docs.appendingPathComponent("report.pdf"))
        try Data(repeating: 0x42, count: 32_768).write(to: root.appendingPathComponent("app.log"))
        try Data(repeating: 0x43, count: 4_096).write(to: root.appendingPathComponent(".DS_Store"))
        try Data(repeating: 0x44, count: 8_192).write(to: appContents.appendingPathComponent("Sample"))
        try Data(repeating: 0x45, count: 20_480).write(to: nodeMods.appendingPathComponent("index.js"))

        // Cyclic symlink pointing back to root — must NOT cause infinite recursion.
        let loopLink = docs.appendingPathComponent("loop_to_root")
        try fm.createSymbolicLink(at: loopLink, withDestinationURL: root)

        return root
    }

    private final class CounterBox: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() {
            lock.lock()
            count += 1
            lock.unlock()
        }
        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }
    }
}

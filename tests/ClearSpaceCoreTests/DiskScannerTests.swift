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

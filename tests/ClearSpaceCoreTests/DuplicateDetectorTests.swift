import Foundation
import ClearSpaceCore

enum DuplicateDetectorTests {
    static func runAll(in runner: TestHarness) async {
        await runner.test("DuplicateDetector: detects exact duplicates and ignores head+tail decoys") {
            let fm = FileManager.default
            let root = URL(fileURLWithPath: "/tmp/clearspace-dup-test-\(UUID().uuidString)")
            let dirA = root.appendingPathComponent("A")
            let dirB = root.appendingPathComponent("B")
            try fm.createDirectory(at: dirA, withIntermediateDirectories: true)
            try fm.createDirectory(at: dirB, withIntermediateDirectories: true)

            // Identical 32 KB files across A and B
            let sharedPayload = Data(repeating: 0x5A, count: 32_768)
            let dup1 = dirA.appendingPathComponent("photo.bin")
            let dup2 = dirB.appendingPathComponent("photo-copy.bin")
            try sharedPayload.write(to: dup1)
            try sharedPayload.write(to: dup2)

            // Same-size 32 KB files sharing identical first 4 KB + last 4 KB but differing in the middle
            let decoy1 = Data(repeating: 0x11, count: 32_768)
            var decoy2 = decoy1
            decoy2[16_000] = 0x99
            try decoy1.write(to: dirA.appendingPathComponent("decoy1.bin"))
            try decoy2.write(to: dirB.appendingPathComponent("decoy2.bin"))

            // Small duplicate below minFileSizeBytes threshold (must be ignored)
            try Data(repeating: 0x33, count: 512).write(to: dirA.appendingPathComponent("tiny1.txt"))
            try Data(repeating: 0x33, count: 512).write(to: dirB.appendingPathComponent("tiny2.txt"))

            let scanner = DiskScanner()
            let scan = try await scanner.scan(rootURL: root)
            let detector = DuplicateDetector()
            let report = try await detector.findDuplicates(
                in: scan.rootNode,
                options: DuplicateScanOptions(minFileSizeBytes: 10_000)
            )

            runner.expectEqual(report.groups.count, 1, "Only the true 32 KB duplicate should be grouped")
            runner.expectEqual(report.totalDuplicateFiles, 1)
            runner.expectEqual(report.groups.first?.sha256.count, 64)
            runner.expect(report.totalWastedBytes >= 32_768, "Expected wastedBytes >= 32768")
            let paths = Set(report.groups.first?.files.map(\.name) ?? [])
            runner.expectEqual(paths, Set(["photo.bin", "photo-copy.bin"]))
        }

        await runner.test("DuplicateDetector: skips hardlinks to same physical inode") {
            let fm = FileManager.default
            let root = URL(fileURLWithPath: "/tmp/clearspace-dup-hl-\(UUID().uuidString)")
            try fm.createDirectory(at: root, withIntermediateDirectories: true)

            let original = root.appendingPathComponent("original.dat")
            let hardlink = root.appendingPathComponent("hardlink.dat")
            try Data(repeating: 0x77, count: 24_576).write(to: original)
            try fm.linkItem(at: original, to: hardlink)

            let scan = try await DiskScanner().scan(rootURL: root)
            let report = try await DuplicateDetector().findDuplicates(
                in: scan.rootNode,
                options: DuplicateScanOptions(minFileSizeBytes: 10_000)
            )

            runner.expectEqual(report.groups.count, 0, "Hardlinks must not be reported as duplicates")
            runner.expectEqual(report.skippedHardlinkCount, 1)
        }

        await runner.test("DuplicateDetector: respects skipInsidePackages flag") {
            let fm = FileManager.default
            let root = URL(fileURLWithPath: "/tmp/clearspace-dup-pkg-\(UUID().uuidString)")
            let pkgA = root.appendingPathComponent("First.app/Contents/Resources")
            let pkgB = root.appendingPathComponent("Second.app/Contents/Resources")
            try fm.createDirectory(at: pkgA, withIntermediateDirectories: true)
            try fm.createDirectory(at: pkgB, withIntermediateDirectories: true)

            let data = Data(repeating: 0xAB, count: 20_480)
            try data.write(to: pkgA.appendingPathComponent("asset.dat"))
            try data.write(to: pkgB.appendingPathComponent("asset.dat"))

            let scan = try await DiskScanner().scan(rootURL: root)
            let detector = DuplicateDetector()

            let skipped = try await detector.findDuplicates(
                in: scan.rootNode,
                options: DuplicateScanOptions(minFileSizeBytes: 10_000, skipInsidePackages: true)
            )
            runner.expectEqual(skipped.groups.count, 0, "Package internals must be skipped by default")

            let included = try await detector.findDuplicates(
                in: scan.rootNode,
                options: DuplicateScanOptions(minFileSizeBytes: 10_000, skipInsidePackages: false)
            )
            runner.expectEqual(included.groups.count, 1, "Package internals should be detected when disabled")
        }

        await runner.test("DuplicateDetector: skips dataless cloud placeholders (allocatedSize == 0)") {
            let fake1 = DiskNode(
                name: "cloud-copy-1.mov",
                url: URL(fileURLWithPath: "/tmp/nonexistent-cloud-1.mov"),
                isDirectory: false,
                allocatedSize: 0,
                logicalSize: 500_000_000,
                fileCount: 1
            )
            let fake2 = DiskNode(
                name: "cloud-copy-2.mov",
                url: URL(fileURLWithPath: "/tmp/nonexistent-cloud-2.mov"),
                isDirectory: false,
                allocatedSize: 0,
                logicalSize: 500_000_000,
                fileCount: 1
            )
            let root = DiskNode(
                name: "cloud",
                url: URL(fileURLWithPath: "/tmp"),
                isDirectory: true,
                allocatedSize: 0,
                logicalSize: 1_000_000_000,
                fileCount: 2,
                children: [fake1, fake2]
            )
            let report = try await DuplicateDetector().findDuplicates(
                in: root,
                options: DuplicateScanOptions(minFileSizeBytes: 100_000)
            )
            runner.expectEqual(report.groups.count, 0, "Dataless files must not be hashed or flagged as wasted space")
            runner.expectEqual(report.totalWastedBytes, 0)
        }

        await runner.test("DuplicateDetector: excludes .Trash so trashed copy is never kept over live copy (CS-01)") {
            let fm = FileManager.default
            let home = URL(fileURLWithPath: "/tmp/clearspace-dup-trash-\(UUID().uuidString)")
            let trashDir = home.appendingPathComponent(".Trash")
            let docsDir = home.appendingPathComponent("Documents/Subfolder/LongName")
            try fm.createDirectory(at: trashDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: docsDir, withIntermediateDirectories: true)

            let payload = Data(repeating: 0x42, count: 24_576)
            let trashedURL = trashDir.appendingPathComponent("a.bin")
            let liveURL = docsDir.appendingPathComponent("live-copy.bin")
            try payload.write(to: trashedURL)
            try payload.write(to: liveURL)
            // Make trashed copy older AND shorter path than the live copy.
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: trashedURL.path)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_000)], ofItemAtPath: liveURL.path)

            let scan = try await DiskScanner().scan(rootURL: home)
            let report = try await DuplicateDetector().findDuplicates(
                in: scan.rootNode,
                options: DuplicateScanOptions(minFileSizeBytes: 10_000)
            )
            runner.expectEqual(report.groups.count, 0, "Trashed copy must be excluded from duplicate detection")
            runner.expectEqual(report.totalDuplicateFiles, 0)
        }

        await runner.test("DuplicateDetector: respects cancellation promptly (CS-06)") {
            let fm = FileManager.default
            let root = URL(fileURLWithPath: "/tmp/clearspace-dup-cancel-\(UUID().uuidString)")
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let payload = Data(repeating: 0x5E, count: 65_536)
            for idx in 0..<40 {
                try payload.write(to: root.appendingPathComponent("f\(idx).bin"))
            }
            let scan = try await DiskScanner().scan(rootURL: root)
            let box = DupTaskBox()
            let task = Task.detached {
                try await DuplicateDetector().findDuplicates(
                    in: scan.rootNode,
                    options: DuplicateScanOptions(minFileSizeBytes: 10_000)
                ) { _ in
                    box.cancel()
                }
            }
            box.set(task)
            do {
                _ = try await task.value
                runner.fail("Expected CancellationError when duplicate scan is cancelled")
            } catch is CancellationError {
                // Expected
            }
        }

        await runner.test("DuplicateDetector: ignores symlinks even when minFileSizeBytes is small") {
            let fm = FileManager.default
            let root = URL(fileURLWithPath: "/tmp/clearspace-dup-sym-\(UUID().uuidString)")
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let realFile = root.appendingPathComponent("real.dat")
            try Data(repeating: 0x91, count: 2_048).write(to: realFile)
            try fm.createSymbolicLink(at: root.appendingPathComponent("link1"), withDestinationURL: realFile)
            try fm.createSymbolicLink(at: root.appendingPathComponent("link2"), withDestinationURL: realFile)

            let scan = try await DiskScanner().scan(rootURL: root)
            let report = try await DuplicateDetector().findDuplicates(
                in: scan.rootNode,
                options: DuplicateScanOptions(minFileSizeBytes: 1)
            )
            runner.expectEqual(report.groups.count, 0, "Symlinks must never be hashed or reported as duplicates")
        }
    }

    private final class DupTaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: Task<DuplicateReport, Error>?
        private var cancelled = false

        func set(_ newTask: Task<DuplicateReport, Error>) {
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
}

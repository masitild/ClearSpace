import Foundation
import ClearSpaceCore

enum ScanSnapshotStoreTests {
    static func runAll(in runner: TestHarness) async {
        await runner.test("ScanSnapshotStore: round-trips compressed LZFSE snapshot losslessly") {
            let dir = URL(fileURLWithPath: "/tmp/clearspace-snap-test-\(UUID().uuidString)")
            let store = ScanSnapshotStore(directoryURL: dir)

            let junk = JunkClassification(
                category: .installersAndDiskImages,
                safety: .reviewRecommended,
                reason: "Installer"
            )
            let dmg = DiskNode(
                name: "Tool.dmg",
                url: URL(fileURLWithPath: "/tmp/sample/Downloads/Tool.dmg"),
                isDirectory: false,
                allocatedSize: 204_800,
                logicalSize: 200_000,
                fileCount: 1,
                modificationDate: Date(timeIntervalSince1970: 1_700_000_000),
                fileExtension: "dmg",
                category: .installers,
                junkClassification: junk
            )
            let downloads = DiskNode(
                name: "Downloads",
                url: URL(fileURLWithPath: "/tmp/sample/Downloads"),
                isDirectory: true,
                allocatedSize: 204_800,
                logicalSize: 200_000,
                fileCount: 1,
                children: [dmg]
            )
            let root = DiskNode(
                name: "sample",
                url: URL(fileURLWithPath: "/tmp/sample"),
                isDirectory: true,
                allocatedSize: 204_800,
                logicalSize: 200_000,
                fileCount: 1,
                children: [downloads]
            )
            let original = ScanResult(
                rootNode: root,
                totalFilesScanned: 1,
                totalDirectoriesScanned: 2,
                skippedPermissionCount: 3,
                inaccessiblePaths: [URL(fileURLWithPath: "/tmp/sample/Restricted")],
                durationSeconds: 0.42
            )

            let t0 = Date(timeIntervalSince1970: 1_700_001_000)
            let savedMeta = try store.save(scanResult: original, capturedAt: t0)
            runner.expectEqual(savedMeta.rootPath, "/tmp/sample")
            runner.expectEqual(savedMeta.totalAllocatedBytes, 204_800)
            runner.expectEqual(savedMeta.reclaimableBytes, 204_800)

            let loaded = try store.loadLatest(for: URL(fileURLWithPath: "/tmp/sample"))
            runner.expect(loaded != nil, "Expected snapshot to load")
            runner.expectEqual(loaded?.scanResult.totalFilesScanned, 1)
            runner.expectEqual(loaded?.scanResult.totalDirectoriesScanned, 2)
            runner.expectEqual(loaded?.scanResult.skippedPermissionCount, 3)
            runner.expectEqual(loaded?.scanResult.inaccessiblePaths.map(\.path), ["/tmp/sample/Restricted"])
            let loadedChild = loaded?.scanResult.rootNode.children.first?.children.first
            runner.expectEqual(loadedChild?.name, "Tool.dmg")
            runner.expectEqual(loadedChild?.junkClassification?.category, .installersAndDiskImages)
        }

        await runner.test("ScanSnapshotStore: loadMostRecent and overwrite keep index clean") {
            let dir = URL(fileURLWithPath: "/tmp/clearspace-snap-multi-\(UUID().uuidString)")
            let store = ScanSnapshotStore(directoryURL: dir)

            let aRoot = DiskNode(name: "A", url: URL(fileURLWithPath: "/tmp/A"), isDirectory: true, allocatedSize: 100, fileCount: 1)
            let bRoot = DiskNode(name: "B", url: URL(fileURLWithPath: "/tmp/B"), isDirectory: true, allocatedSize: 200, fileCount: 2)
            let aRootNew = DiskNode(name: "A", url: URL(fileURLWithPath: "/tmp/A"), isDirectory: true, allocatedSize: 500, fileCount: 5)

            try store.save(
                scanResult: ScanResult(rootNode: aRoot, totalFilesScanned: 1, totalDirectoriesScanned: 1, skippedPermissionCount: 0, inaccessiblePaths: [], durationSeconds: 0.1),
                capturedAt: Date(timeIntervalSince1970: 100)
            )
            try store.save(
                scanResult: ScanResult(rootNode: bRoot, totalFilesScanned: 2, totalDirectoriesScanned: 1, skippedPermissionCount: 0, inaccessiblePaths: [], durationSeconds: 0.1),
                capturedAt: Date(timeIntervalSince1970: 200)
            )
            try store.save(
                scanResult: ScanResult(rootNode: aRootNew, totalFilesScanned: 5, totalDirectoriesScanned: 1, skippedPermissionCount: 0, inaccessiblePaths: [], durationSeconds: 0.2),
                capturedAt: Date(timeIntervalSince1970: 300)
            )

            let list = store.listMetadata()
            runner.expectEqual(list.count, 2, "Overwriting A must not duplicate index entries")
            runner.expectEqual(list.first?.rootPath, "/tmp/A")
            runner.expectEqual(list.first?.totalAllocatedBytes, 500)

            let recent = try store.loadMostRecent()
            runner.expectEqual(recent?.metadata.rootPath, "/tmp/A")
            runner.expectEqual(recent?.scanResult.rootNode.allocatedSize, 500)
        }
    }
}

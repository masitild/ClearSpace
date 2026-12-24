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

        await runner.test("ScanSnapshotStore: keeps Quick Scan and full scan snapshots separately (CS-10)") {
            let dir = URL(fileURLWithPath: "/tmp/clearspace-snap-keys-\(UUID().uuidString)")
            let store = ScanSnapshotStore(directoryURL: dir)
            let rootURL = URL(fileURLWithPath: "/tmp/HomeSample")

            let fullNode = DiskNode(name: "HomeSample", url: rootURL, isDirectory: true, allocatedSize: 1_000, fileCount: 10)
            let quickNode = DiskNode(name: "HomeSample", url: rootURL, isDirectory: true, allocatedSize: 900, fileCount: 8, isShallowSummary: true)

            try store.save(
                scanResult: ScanResult(rootNode: fullNode, totalFilesScanned: 10, totalDirectoriesScanned: 3, skippedPermissionCount: 0, inaccessiblePaths: [], maxDepth: nil, excludedCloudDrives: true, durationSeconds: 1.0),
                capturedAt: Date(timeIntervalSince1970: 100)
            )
            try store.save(
                scanResult: ScanResult(rootNode: quickNode, totalFilesScanned: 8, totalDirectoriesScanned: 2, skippedPermissionCount: 0, inaccessiblePaths: [], maxDepth: 2, excludedCloudDrives: true, durationSeconds: 0.2),
                capturedAt: Date(timeIntervalSince1970: 200)
            )

            let list = store.listMetadata()
            runner.expectEqual(list.count, 2, "Quick Scan must NOT overwrite the full snapshot")

            let loadedFull = try store.loadLatest(for: rootURL, maxDepth: nil, excludedCloudDrives: true)
            runner.expectEqual(loadedFull?.scanResult.totalFilesScanned, 10)
            runner.expect(loadedFull?.scanResult.maxDepth == nil)

            let loadedQuick = try store.loadLatest(for: rootURL, maxDepth: 2, excludedCloudDrives: true)
            runner.expectEqual(loadedQuick?.scanResult.totalFilesScanned, 8)
            runner.expectEqual(loadedQuick?.scanResult.maxDepth, 2)

            // Default lookup prefers the full-depth snapshot over the newer Quick Scan.
            let defaultLoaded = try store.loadLatest(for: rootURL)
            runner.expectEqual(defaultLoaded?.scanResult.totalFilesScanned, 10)
        }

        await runner.test("ScanSnapshotStore: concurrent saves preserve all index entries with flock (CS-13)") {
            let dir = URL(fileURLWithPath: "/tmp/clearspace-snap-flock-\(UUID().uuidString)")
            let storeA = ScanSnapshotStore(directoryURL: dir)
            let storeB = ScanSnapshotStore(directoryURL: dir)

            try await withThrowingTaskGroup(of: Void.self) { group in
                for i in 0..<12 {
                    let store = (i % 2 == 0) ? storeA : storeB
                    group.addTask {
                        let path = "/tmp/concurrent-\(i)"
                        let node = DiskNode(name: "c\(i)", url: URL(fileURLWithPath: path), isDirectory: true, allocatedSize: Int64(i + 1) * 100, fileCount: 1)
                        let result = ScanResult(rootNode: node, totalFilesScanned: 1, totalDirectoriesScanned: 1, skippedPermissionCount: 0, inaccessiblePaths: [], durationSeconds: 0.05)
                        try store.save(scanResult: result, capturedAt: Date(timeIntervalSince1970: Double(1000 + i)))
                    }
                }
                try await group.waitForAll()
            }

            let meta = storeA.listMetadata()
            runner.expectEqual(meta.count, 12, "All 12 concurrent snapshot entries must persist without index clobbering")
        }
    }
}

import Foundation
import ClearSpaceCore

enum DiskTreeUpdaterTests {
    static func runAll(in runner: TestHarness) async {
        await runner.test("DiskTreeUpdater: collapseNestedTargets deduplicates and collapses descendants") {
            let root = URL(fileURLWithPath: "/tmp/cs-collapse")
            let dirA = DiskNode(name: "A", url: root.appendingPathComponent("A"), isDirectory: true, allocatedSize: 1000, fileCount: 2)
            let fileA1 = DiskNode(name: "a1.bin", url: root.appendingPathComponent("A/a1.bin"), isDirectory: false, allocatedSize: 600, fileCount: 1)
            let fileA2 = DiskNode(name: "a2.bin", url: root.appendingPathComponent("A/sub/a2.bin"), isDirectory: false, allocatedSize: 400, fileCount: 1)
            let fileB = DiskNode(name: "b.bin", url: root.appendingPathComponent("b.bin"), isDirectory: false, allocatedSize: 300, fileCount: 1)
            let dirADup = DiskNode(name: "A", url: root.appendingPathComponent("A"), isDirectory: true, allocatedSize: 1000, fileCount: 2)

            let collapsed = DiskTreeUpdater.collapseNestedTargets([fileA1, dirA, fileA2, fileB, dirADup])
            runner.expectEqual(collapsed.count, 2, "Expected only dirA and fileB after collapsing")
            runner.expectEqual(collapsed[0].url.path, dirA.url.path)
            runner.expectEqual(collapsed[1].url.path, fileB.url.path)
        }

        await runner.test("DiskTreeUpdater: prune updates totals, preserves untouched subtrees, and keeps IDs") {
            let rootURL = URL(fileURLWithPath: "/tmp/cs-prune")
            let untouchedFile = DiskNode(
                name: "keep.txt",
                url: rootURL.appendingPathComponent("Untouched/keep.txt"),
                isDirectory: false,
                allocatedSize: 2048,
                fileCount: 1
            )
            let untouchedDir = DiskNode(
                name: "Untouched",
                url: rootURL.appendingPathComponent("Untouched"),
                isDirectory: true,
                allocatedSize: 2048,
                fileCount: 1,
                children: [untouchedFile]
            )

            let trashFile = DiskNode(
                name: "old.log",
                url: rootURL.appendingPathComponent("Target/old.log"),
                isDirectory: false,
                allocatedSize: 4096,
                fileCount: 1,
                junkClassification: JunkClassification(category: .logsAndDiagnostics, safety: .highConfidenceSafe, reason: "test")
            )
            let keepInTarget = DiskNode(
                name: "notes.md",
                url: rootURL.appendingPathComponent("Target/notes.md"),
                isDirectory: false,
                allocatedSize: 1024,
                fileCount: 1
            )
            let targetDir = DiskNode(
                name: "Target",
                url: rootURL.appendingPathComponent("Target"),
                isDirectory: true,
                allocatedSize: 5120,
                fileCount: 2,
                reclaimableSize: 4096,
                children: [trashFile, keepInTarget]
            )

            let junkChild = DiskNode(
                name: "cache.bin",
                url: rootURL.appendingPathComponent("node_modules/cache.bin"),
                isDirectory: false,
                allocatedSize: 8192,
                fileCount: 1
            )
            let junkDir = DiskNode(
                name: "node_modules",
                url: rootURL.appendingPathComponent("node_modules"),
                isDirectory: true,
                allocatedSize: 8192,
                fileCount: 1,
                junkClassification: JunkClassification(category: .developerArtifacts, safety: .reviewRecommended, reason: "test"),
                reclaimableSize: 8192,
                children: [junkChild]
            )

            let root = DiskNode(
                name: "cs-prune",
                url: rootURL,
                isDirectory: true,
                allocatedSize: 15360,
                fileCount: 4,
                reclaimableSize: 12288,
                children: [junkDir, targetDir, untouchedDir]
            )
            let scan = ScanResult(
                rootNode: root,
                totalFilesScanned: 4,
                totalDirectoriesScanned: 4,
                skippedPermissionCount: 0,
                inaccessiblePaths: [],
                durationSeconds: 0.1
            )

            // Pass both junkDir and its nested junkChild to verify no double-counting.
            let pruned = DiskTreeUpdater.prune(
                scanResult: scan,
                removedURLs: [trashFile.url, junkDir.url, junkChild.url]
            )
            runner.expectEqual(pruned.removedNodeCount, 2, "junkChild must collapse under junkDir")
            runner.expectEqual(pruned.removedAllocatedBytes, 12288)
            runner.expectEqual(pruned.removedFileCount, 2)
            runner.expectEqual(pruned.removedDirectoryCount, 1)

            let newRoot = pruned.scanResult.rootNode
            runner.expectEqual(newRoot.id, root.id, "Root UUID must be preserved")
            runner.expectEqual(newRoot.allocatedSize, 3072)
            runner.expectEqual(newRoot.fileCount, 2)
            runner.expectEqual(newRoot.reclaimableSize, 0)
            runner.expectEqual(pruned.scanResult.totalFilesScanned, 2)
            runner.expectEqual(pruned.scanResult.totalDirectoriesScanned, 3)

            // Untouched sibling subtree must keep exact pointer identity (`===`).
            let survivingUntouched = newRoot.children.first { $0.name == "Untouched" }
            runner.expect(survivingUntouched === untouchedDir, "Untouched sibling subtree must be reused by identity")

            let survivingTarget = newRoot.children.first { $0.name == "Target" }
            runner.expectEqual(survivingTarget?.id, targetDir.id)
            runner.expectEqual(survivingTarget?.allocatedSize, 1024)
            runner.expectEqual(survivingTarget?.children.count, 1)
            runner.expectEqual(newRoot.children.first?.name, "Untouched", "Children must remain sorted descending by size")
        }

        await runner.test("DiskTreeUpdater: prune handles shallow summary and Hotspots virtual root") {
            let home = URL(fileURLWithPath: "/tmp/cs-hotspots")
            let dl = DiskNode(
                name: "Downloads",
                url: home.appendingPathComponent("Downloads"),
                isDirectory: true,
                allocatedSize: 4096,
                fileCount: 3,
                isShallowSummary: true,
                children: []
            )
            let caches = DiskNode(
                name: "Caches",
                url: home.appendingPathComponent("Library/Caches"),
                isDirectory: true,
                allocatedSize: 8192,
                fileCount: 5,
                isShallowSummary: true,
                children: []
            )
            let virtualRoot = DiskNode(
                name: "Big Unneeded Hotspots",
                url: home,
                isDirectory: true,
                allocatedSize: 12288,
                fileCount: 8,
                children: [caches, dl]
            )
            let scan = ScanResult(
                rootNode: virtualRoot,
                totalFilesScanned: 8,
                totalDirectoriesScanned: 2,
                skippedPermissionCount: 0,
                inaccessiblePaths: [],
                durationSeconds: 0.05
            )

            let pruned = DiskTreeUpdater.prune(
                scanResult: scan,
                removedURLs: [caches.url],
                isHotspotsVirtualRoot: true
            )
            runner.expectEqual(pruned.removedNodeCount, 1)
            runner.expectEqual(pruned.removedFileCount, 5)
            runner.expectEqual(pruned.scanResult.rootNode.allocatedSize, 4096)
            runner.expectEqual(pruned.scanResult.rootNode.children.count, 1)
            runner.expect(pruned.scanResult.rootNode.children[0] === dl)
        }

        await runner.test("DiskTreeUpdater: reconcileNavigationStack preserves path or steps up cleanly") {
            let rootURL = URL(fileURLWithPath: "/tmp/cs-nav")
            let sub = DiskNode(name: "Sub", url: rootURL.appendingPathComponent("Sub"), isDirectory: true, allocatedSize: 100, fileCount: 1)
            let oldRoot = DiskNode(name: "cs-nav", url: rootURL, isDirectory: true, allocatedSize: 100, fileCount: 1, children: [sub])

            let updatedSub = DiskNode(id: sub.id, name: "Sub", url: sub.url, isDirectory: true, allocatedSize: 50, fileCount: 1)
            let updatedRoot = DiskNode(id: oldRoot.id, name: "cs-nav", url: rootURL, isDirectory: true, allocatedSize: 50, fileCount: 1, children: [updatedSub])

            let keptStack = DiskTreeUpdater.reconcileNavigationStack([oldRoot, sub], in: updatedRoot)
            runner.expectEqual(keptStack.count, 2)
            runner.expect(keptStack[1] === updatedSub, "Surviving folder should resolve to updated node")

            let emptyRoot = DiskNode(id: oldRoot.id, name: "cs-nav", url: rootURL, isDirectory: true, allocatedSize: 0, fileCount: 0, children: [])
            let steppedUp = DiskTreeUpdater.reconcileNavigationStack([oldRoot, sub], in: emptyRoot)
            runner.expectEqual(steppedUp.count, 1, "Missing current folder should step up to surviving parent")
            runner.expect(steppedUp[0] === emptyRoot)
        }

        await runner.test("DiskTreeUpdater: applyFilesystemEvents refreshes only affected subtree using realpath") {
            let fm = FileManager.default
            let base = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("clearspace-tree-upd-\(UUID().uuidString)")
            let rootURL = base.appendingPathComponent("root")
            let outsideURL = base.appendingPathComponent("outside")
            let untouchedDirURL = rootURL.appendingPathComponent("Untouched")
            let changedDirURL = rootURL.appendingPathComponent("Changed")
            try fm.createDirectory(at: untouchedDirURL, withIntermediateDirectories: true)
            try fm.createDirectory(at: changedDirURL, withIntermediateDirectories: true)
            try fm.createDirectory(at: outsideURL, withIntermediateDirectories: true)
            defer { try? fm.trashItem(at: base, resultingItemURL: nil) }

            let keepFile = untouchedDirURL.appendingPathComponent("keep.bin")
            try Data(repeating: 0x11, count: 10_000).write(to: keepFile)
            let victimFile = changedDirURL.appendingPathComponent("victim.bin")
            try Data(repeating: 0x22, count: 12_000).write(to: victimFile)

            let scanner = DiskScanner()
            let initial = try await scanner.scan(rootURL: rootURL)
            guard let initialUntouched = initial.rootNode.children.first(where: { $0.name == "Untouched" }) else {
                runner.fail("Expected Untouched dir")
                return
            }

            // Use POSIX realpath (e.g. /private/var/folders/...) to match what macOS FSEvents emits.
            func realPath(_ url: URL) -> String {
                if let ptr = realpath(url.path, nil) {
                    defer { free(ptr) }
                    return String(cString: ptr)
                }
                return url.path
            }

            // 1. Add a new file, grow nothing, and move victim out to simulate external Trash.
            let addedFile = changedDirURL.appendingPathComponent("added.bin")
            try Data(repeating: 0x33, count: 20_000).write(to: addedFile)
            try fm.moveItem(at: victimFile, to: outsideURL.appendingPathComponent("victim.bin"))

            let afterAddMove = await DiskTreeUpdater.applyFilesystemEvents(
                to: initial,
                eventPaths: [realPath(addedFile), realPath(victimFile)],
                scanner: scanner
            )
            guard let updated1 = afterAddMove else {
                runner.fail("Expected updated ScanResult after add/remove events")
                return
            }

            let fresh1 = try await scanner.scan(rootURL: rootURL)
            runner.expectEqual(updated1.rootNode.allocatedSize, fresh1.rootNode.allocatedSize, "Sizes must match fresh scan")
            runner.expectEqual(updated1.rootNode.fileCount, fresh1.rootNode.fileCount, "File count must match fresh scan")

            let reusedUntouched = updated1.rootNode.children.first { $0.name == "Untouched" }
            runner.expect(reusedUntouched === initialUntouched, "Untouched sibling subtree must be reused unchanged")

            // 2. Rename added.bin -> renamed.bin and grow it.
            let renamedFile = changedDirURL.appendingPathComponent("renamed.bin")
            try fm.moveItem(at: addedFile, to: renamedFile)
            try Data(repeating: 0x44, count: 40_000).write(to: renamedFile)

            let afterRename = await DiskTreeUpdater.applyFilesystemEvents(
                to: updated1,
                eventPaths: [realPath(addedFile), realPath(renamedFile)],
                scanner: scanner
            )
            guard let updated2 = afterRename else {
                runner.fail("Expected updated ScanResult after rename/grow")
                return
            }
            let fresh2 = try await scanner.scan(rootURL: rootURL)
            runner.expectEqual(updated2.rootNode.allocatedSize, fresh2.rootNode.allocatedSize)
            runner.expectEqual(updated2.rootNode.fileCount, fresh2.rootNode.fileCount)
            let changedNames = updated2.rootNode.children.first { $0.name == "Changed" }?.children.map(\.name) ?? []
            runner.expectEqual(changedNames, ["renamed.bin"])
        }
    }
}

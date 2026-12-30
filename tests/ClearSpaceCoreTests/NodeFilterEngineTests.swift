import Foundation
import ClearSpaceCore

enum NodeFilterEngineTests {
    static func runAll(in runner: TestHarness) async {
        await runner.test("NodeFilterEngine: filters by category and multi-extension query") {
            let root = buildSampleTree()
            var criteria = FilterCriteria(selectedCategories: [.videos], scope: .allMatchingFiles)
            let videoResult = NodeFilterEngine.filteredItems(root: root, currentFolder: root, criteria: criteria)
            runner.expectEqual(videoResult.items.map(\.name), ["vacation.mp4"])

            criteria = FilterCriteria(customExtensionQuery: ".pdf, dmg", scope: .allMatchingFiles)
            let extResult = NodeFilterEngine.filteredItems(root: root, currentFolder: root, criteria: criteria)
            runner.expectEqual(Set(extResult.items.map(\.name)), Set(["tax-return.pdf", "Slack.dmg"]))
        }

        await runner.test("NodeFilterEngine: filters by size preset and custom MB range") {
            let root = buildSampleTree()
            var criteria = FilterCriteria(sizePreset: .over500MB, scope: .allMatchingFiles)
            let big = NodeFilterEngine.filteredItems(root: root, currentFolder: root, criteria: criteria)
            runner.expectEqual(big.items.map(\.name), ["vacation.mp4"])

            criteria = FilterCriteria(
                sizePreset: .custom,
                customMinMB: 100,
                customMaxMB: 300,
                scope: .allMatchingFiles
            )
            let range = NodeFilterEngine.filteredItems(root: root, currentFolder: root, criteria: criteria)
            runner.expectEqual(Set(range.items.map(\.name)), Set(["Slack.dmg", "chunk.bin"]))
        }

        await runner.test("NodeFilterEngine: junk breakdown avoids double counting") {
            let root = buildSampleTree()
            let summary = NodeFilterEngine.junkBreakdown(for: root)
            runner.expectEqual(summary.totalReclaimableBytes, 350_000_000)
            runner.expectEqual(summary.totalItemCount, 2)
            runner.expectEqual(summary.groups.first?.category, .developerArtifacts)
            runner.expectEqual(summary.groups.first?.itemCount, 1)
        }

        await runner.test("NodeFilterEngine: onlyNotNeeded flat scope returns junk directory once") {
            let root = buildSampleTree()
            let criteria = FilterCriteria(onlyNotNeeded: true, scope: .allMatchingFiles)
            let result = NodeFilterEngine.filteredItems(root: root, currentFolder: root, criteria: criteria)
            runner.expectEqual(Set(result.items.map(\.name)), Set(["node_modules", "Slack.dmg"]))
            runner.expectEqual(result.totalMatchedBytes, 350_000_000)
        }

        await runner.test("NodeFilterEngine: category and extension breakdowns aggregate accurately") {
            let root = buildSampleTree()
            let categories = NodeFilterEngine.categoryBreakdown(for: root)
            runner.expectEqual(categories.first?.category, .videos)
            runner.expectEqual(categories.reduce(0) { $0 + $1.totalBytes }, 952_500_000)

            let exts = NodeFilterEngine.extensionBreakdown(for: root)
            runner.expectEqual(exts.first?.fileExtension, "mp4")
        }

        await runner.test("NodeFilterEngine: includes Quick Scan shallow summaries in breakdowns and flat filtering") {
            let shallow = DiskNode(
                name: "DeepSummary",
                url: URL(fileURLWithPath: "/Users/me/DeepSummary"),
                isDirectory: true,
                allocatedSize: 500_000_000,
                fileCount: 42,
                category: .other,
                isShallowSummary: true,
                children: []
            )
            let video = DiskNode(
                name: "clip.mp4",
                url: URL(fileURLWithPath: "/Users/me/clip.mp4"),
                isDirectory: false,
                allocatedSize: 500_000_000,
                fileCount: 1,
                fileExtension: "mp4",
                category: .videos
            )
            let root = DiskNode(
                name: "me",
                url: URL(fileURLWithPath: "/Users/me"),
                isDirectory: true,
                allocatedSize: 1_000_000_000,
                fileCount: 43,
                children: [video, shallow]
            )
            let cats = NodeFilterEngine.categoryBreakdown(for: root)
            runner.expectEqual(cats.reduce(0) { $0 + $1.totalBytes }, 1_000_000_000)
            let exts = NodeFilterEngine.extensionBreakdown(for: root)
            runner.expect(abs((exts.first?.percentage ?? 0) - 50.0) < 0.01, "Extension share must use full total including shallow summary")
            let flat = NodeFilterEngine.filteredItems(
                root: root,
                currentFolder: root,
                criteria: FilterCriteria(searchQuery: "DeepSummary", scope: .allMatchingFiles)
            )
            runner.expectEqual(flat.items.map(\.name), ["DeepSummary"])
        }
    }

    private static func buildSampleTree() -> DiskNode {
        let video = DiskNode(
            name: "vacation.mp4",
            url: URL(fileURLWithPath: "/Users/me/Movies/vacation.mp4"),
            isDirectory: false,
            allocatedSize: 600_000_000,
            fileCount: 1,
            fileExtension: "mp4",
            category: .videos
        )
        let pdf = DiskNode(
            name: "tax-return.pdf",
            url: URL(fileURLWithPath: "/Users/me/Documents/tax-return.pdf"),
            isDirectory: false,
            allocatedSize: 2_500_000,
            fileCount: 1,
            fileExtension: "pdf",
            category: .documents
        )
        let dmg = DiskNode(
            name: "Slack.dmg",
            url: URL(fileURLWithPath: "/Users/me/Downloads/Slack.dmg"),
            isDirectory: false,
            allocatedSize: 150_000_000,
            fileCount: 1,
            fileExtension: "dmg",
            category: .installers,
            junkClassification: JunkClassification(
                category: .installersAndDiskImages,
                safety: .reviewRecommended,
                reason: "Installer"
            )
        )
        let cacheInner = DiskNode(
            name: "chunk.bin",
            url: URL(fileURLWithPath: "/Users/me/project/node_modules/chunk.bin"),
            isDirectory: false,
            allocatedSize: 200_000_000,
            fileCount: 1,
            fileExtension: "bin",
            category: .other,
            junkClassification: JunkClassification(
                category: .developerArtifacts,
                safety: .reviewRecommended,
                reason: "Inner"
            )
        )
        let nodeModules = DiskNode(
            name: "node_modules",
            url: URL(fileURLWithPath: "/Users/me/project/node_modules"),
            isDirectory: true,
            allocatedSize: 200_000_000,
            fileCount: 1,
            category: .codeAndDev,
            junkClassification: JunkClassification(
                category: .developerArtifacts,
                safety: .reviewRecommended,
                reason: "node_modules"
            ),
            reclaimableSize: 200_000_000,
            children: [cacheInner]
        )
        let project = DiskNode(
            name: "project",
            url: URL(fileURLWithPath: "/Users/me/project"),
            isDirectory: true,
            allocatedSize: 200_000_000,
            fileCount: 1,
            category: .other,
            children: [nodeModules]
        )
        let movies = DiskNode(
            name: "Movies",
            url: URL(fileURLWithPath: "/Users/me/Movies"),
            isDirectory: true,
            allocatedSize: 600_000_000,
            fileCount: 1,
            category: .other,
            children: [video]
        )
        let docs = DiskNode(
            name: "Documents",
            url: URL(fileURLWithPath: "/Users/me/Documents"),
            isDirectory: true,
            allocatedSize: 2_500_000,
            fileCount: 1,
            category: .other,
            children: [pdf]
        )
        let downloads = DiskNode(
            name: "Downloads",
            url: URL(fileURLWithPath: "/Users/me/Downloads"),
            isDirectory: true,
            allocatedSize: 150_000_000,
            fileCount: 1,
            category: .other,
            children: [dmg]
        )

        return DiskNode(
            name: "me",
            url: URL(fileURLWithPath: "/Users/me"),
            isDirectory: true,
            allocatedSize: 952_500_000,
            fileCount: 4,
            category: .other,
            children: [movies, project, downloads, docs]
        )
    }
}

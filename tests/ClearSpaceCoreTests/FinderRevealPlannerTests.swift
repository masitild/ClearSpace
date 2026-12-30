import Darwin
import Foundation
import ClearSpaceCore

enum FinderRevealPlannerTests {
    static func runAll(in runner: TestHarness) async {
        let tempRoot = URL(fileURLWithPath: "/tmp")
            .appendingPathComponent("clearspace-reveal-test-\(UUID().uuidString)")
        let fm = FileManager.default
        try? fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        let resolvedRoot = tempRoot.resolvingSymlinksInPath().standardizedFileURL

        await runner.test("FinderRevealPlanner: regular visible file resolves symlinked ancestor") {
            let fileURL = tempRoot.appendingPathComponent("sample.txt")
            try Data("hello".utf8).write(to: fileURL)

            let action = FinderRevealPlanner.plan(for: fileURL, isDirectory: false, isPackage: false)
            runner.expectEqual(
                action,
                .revealItem(url: resolvedRoot.appendingPathComponent("sample.txt"), isHiddenFile: false)
            )
        }

        await runner.test("FinderRevealPlanner: regular visible directory reveals in parent") {
            let dirURL = tempRoot.appendingPathComponent("Projects")
            try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)

            let action = FinderRevealPlanner.plan(for: dirURL, isDirectory: true, isPackage: false)
            runner.expectEqual(
                action,
                .revealItem(url: resolvedRoot.appendingPathComponent("Projects"), isHiddenFile: false)
            )
        }

        await runner.test("FinderRevealPlanner: hidden dot-directory opens directly") {
            let hiddenDir = tempRoot.appendingPathComponent(".cache")
            try fm.createDirectory(at: hiddenDir, withIntermediateDirectories: true)

            let action = FinderRevealPlanner.plan(for: hiddenDir, isDirectory: true, isPackage: false)
            runner.expectEqual(
                action,
                .openDirectoryDirectly(
                    url: resolvedRoot.appendingPathComponent(".cache"),
                    reason: .hiddenDirectory
                )
            )
        }

        await runner.test("FinderRevealPlanner: UF_HIDDEN directory opens directly") {
            let flaggedDir = tempRoot.appendingPathComponent("LibraryLike")
            try fm.createDirectory(at: flaggedDir, withIntermediateDirectories: true)
            let result = chflags(flaggedDir.path, UInt32(UF_HIDDEN))
            runner.expectEqual(result, 0, "Expected chflags(UF_HIDDEN) to succeed")

            let action = FinderRevealPlanner.plan(for: flaggedDir, isDirectory: true, isPackage: false)
            runner.expectEqual(
                action,
                .openDirectoryDirectly(
                    url: resolvedRoot.appendingPathComponent("LibraryLike"),
                    reason: .hiddenDirectory
                )
            )
        }

        await runner.test("FinderRevealPlanner: hidden file reveals with isHiddenFile=true") {
            let hiddenFile = tempRoot.appendingPathComponent(".DS_Store")
            try Data([0x00]).write(to: hiddenFile)

            let action = FinderRevealPlanner.plan(for: hiddenFile, isDirectory: false, isPackage: false)
            runner.expectEqual(
                action,
                .revealItem(url: resolvedRoot.appendingPathComponent(".DS_Store"), isHiddenFile: true)
            )
        }

        await runner.test("FinderRevealPlanner: broken leaf symlink under symlinked ancestor stays revealItem") {
            let realDir = tempRoot.appendingPathComponent("RealDir")
            let symlinkAncestor = tempRoot.appendingPathComponent("LinkAncestor")
            try fm.createDirectory(at: realDir, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: symlinkAncestor, withDestinationURL: realDir)

            let brokenLink = realDir.appendingPathComponent("dangling-link")
            try fm.createSymbolicLink(
                atPath: brokenLink.path,
                withDestinationPath: "/nonexistent/clearspace/target"
            )

            let viaAncestor = symlinkAncestor.appendingPathComponent("dangling-link")
            let action = FinderRevealPlanner.plan(for: viaAncestor, isDirectory: false, isPackage: false)
            let expected = resolvedRoot
                .appendingPathComponent("RealDir")
                .appendingPathComponent("dangling-link")
            runner.expectEqual(action, .revealItem(url: expected, isHiddenFile: false))
        }

        await runner.test("FinderRevealPlanner: missing file falls back to nearest existing parent") {
            let existingDir = tempRoot.appendingPathComponent("ExistingParent")
            try fm.createDirectory(at: existingDir, withIntermediateDirectories: true)
            let missingNested = existingDir
                .appendingPathComponent("gone-dir")
                .appendingPathComponent("gone-file.dmg")

            let action = FinderRevealPlanner.plan(for: missingNested, isDirectory: false, isPackage: false)
            var realBuf = [CChar](repeating: 0, count: Int(PATH_MAX))
            let expectedExisting: URL
            if let ptr = realpath(existingDir.path, &realBuf) {
                expectedExisting = URL(fileURLWithPath: String(cString: ptr), isDirectory: true)
            } else {
                expectedExisting = existingDir.resolvingSymlinksInPath().standardizedFileURL
            }
            runner.expectEqual(action, .openExistingParent(url: expectedExisting))
        }

        await runner.test("FinderRevealPlanner: root path opens directly as volumeRoot") {
            let action = FinderRevealPlanner.plan(
                for: URL(fileURLWithPath: "/"),
                isDirectory: true,
                isPackage: false
            )
            runner.expectEqual(
                action,
                .openDirectoryDirectly(url: URL(fileURLWithPath: "/"), reason: .volumeRoot)
            )
        }

        await runner.test("FinderRevealPlanner: missing path under symlinked /tmp resolves to /private/tmp") {
            let missing = URL(fileURLWithPath: "/tmp/clearspace-missing-dir-\(UUID().uuidString)/file.dmg")
            let action = FinderRevealPlanner.plan(for: missing, isDirectory: false, isPackage: false)
            runner.expectEqual(
                action,
                .openExistingParent(url: URL(fileURLWithPath: "/private/tmp"))
            )
        }
    }
}

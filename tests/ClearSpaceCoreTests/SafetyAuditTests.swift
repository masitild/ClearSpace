import Foundation
import ClearSpaceCore

enum SafetyAuditTests {
    static func runAll(in runner: TestHarness) async {
        await runner.test("SafetyAudit: zero permanent deletion APIs; trashItem isolated to SafeTrashExecutor") {
            let projectRoot = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            let sourcesURL = projectRoot.appendingPathComponent("Sources")

            runner.expect(FileManager.default.fileExists(atPath: sourcesURL.path), "Sources directory must exist")

            let permanentlyForbidden = [
                ".removeItem(",
                "Darwin.unlink(",
                "unlink(",
                "rmdir(",
                "truncate(",
                "rm -rf",
            ]
            let allowedTrashRelativePath = "Sources/ClearSpaceCore/Safety/SafeTrashExecutor.swift"

            let enumerator = FileManager.default.enumerator(
                at: sourcesURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )

            var checkedFiles = 0
            var violations: [String] = []
            var trashFileCount = 0

            while let fileURL = enumerator?.nextObject() as? URL {
                guard fileURL.pathExtension == "swift" else { continue }
                checkedFiles += 1
                let relative = fileURL.path.replacingOccurrences(of: projectRoot.path + "/", with: "")
                let raw = try String(contentsOf: fileURL, encoding: .utf8)
                let stripped = stripSwiftComments(raw)

                for pattern in permanentlyForbidden {
                    if stripped.contains(pattern) {
                        violations.append("\(relative): contains forbidden permanent-deletion API '\(pattern)'")
                    }
                }
                if stripped.contains(".trashItem(") {
                    if relative == allowedTrashRelativePath {
                        trashFileCount += 1
                    } else {
                        violations.append("\(relative): .trashItem( is permitted ONLY in \(allowedTrashRelativePath)")
                    }
                }
            }

            runner.expect(checkedFiles > 0, "Expected to audit Swift files in Sources/")
            runner.expectEqual(trashFileCount, 1, "Expected .trashItem( strictly inside SafeTrashExecutor.swift")
            runner.expect(violations.isEmpty, "Found forbidden destructive APIs:\n\(violations.joined(separator: "\n"))")
        }

        await runner.test("SafetyAudit: SafetyGuard starts locked in Read-Only mode") {
            let guardEngine = SafetyGuard(homeDirectory: "/Users/testuser")
            runner.expectEqual(guardEngine.mode, .readOnlyLocked)
            runner.expect(!guardEngine.isDeletionEnabled, "Deletion must be disabled on launch")
            runner.expectEqual(guardEngine.activeHooks.count, 3)

            let req = DeletionRequest(
                targets: [URL(fileURLWithPath: "/Users/testuser/Downloads/old.dmg")],
                totalBytes: 123_456,
                explicitDisclosureStatement: "This WILL DELETE 1 item (123 KB).",
                userPermissionGranted: true
            )

            do {
                try guardEngine.requestDeletion(req)
                runner.fail("Expected readOnlyModeActive error to be thrown")
            } catch let SafetyGuardError.readOnlyModeActive(reason) {
                runner.expect(reason.uppercased().contains("WILL DELETE"), "Reason must mention WILL DELETE")
            } catch {
                runner.fail("Unexpected error: \(error)")
            }

            runner.expectEqual(guardEngine.auditLog.count, 1)
            runner.expectEqual(guardEngine.auditLog.first?.outcome, .blockedReadOnly)
        }

        await runner.test("SafetyAudit: protected system and root paths remain blocked even when unlocked") {
            let guardEngine = SafetyGuard(homeDirectory: "/Users/testuser")
            guardEngine.unlockMoveToTrashMode()
            runner.expectEqual(guardEngine.mode, .moveToTrashUnlocked)
            runner.expect(guardEngine.isDeletionEnabled)

            let protectedTargets = [
                "/",
                "/System/Library/Frameworks",
                "/usr/bin",
                "/Users/testuser",
                "/Users/testuser/Library",
                "/Users/testuser/Downloads",
                "/workspace/ClearSpace/.agents/hooks/deletion_guard.py",
            ]

            for path in protectedTargets {
                let url = URL(fileURLWithPath: path)
                runner.expect(guardEngine.isProtectedPath(url), "Expected \(path) to be protected")

                let req = DeletionRequest(
                    targets: [url],
                    totalBytes: 100,
                    explicitDisclosureStatement: "WILL DELETE 1 item",
                    userPermissionGranted: true
                )
                do {
                    try guardEngine.requestDeletion(req)
                    runner.fail("Expected protectedPath error for \(path)")
                } catch SafetyGuardError.protectedPath {
                    // Expected
                } catch {
                    runner.fail("Expected protectedPath error for \(path), got \(error)")
                }
            }

            runner.expect(!guardEngine.isProtectedPath(URL(fileURLWithPath: "/Users/testuser/Downloads/installer.dmg")))
            runner.expect(!guardEngine.isProtectedPath(URL(fileURLWithPath: "/Users/testuser/Library/Caches/com.example")))
        }

        await runner.test("SafetyAudit: ExplicitDisclosureHook checks WILL DELETE, count, and permission") {
            let hook = ExplicitDisclosureHook()
            let target = URL(fileURLWithPath: "/Users/testuser/Downloads/test.dmg")

            let noPermission = DeletionRequest(
                targets: [target],
                totalBytes: 1024,
                explicitDisclosureStatement: "This WILL DELETE 1 item",
                userPermissionGranted: false
            )
            runner.expect(isMissingDisclosure(hook.evaluate(noPermission)), "Should block without permission")

            let missingPhrase = DeletionRequest(
                targets: [target],
                totalBytes: 1024,
                explicitDisclosureStatement: "Removing 1 item now",
                userPermissionGranted: true
            )
            runner.expect(isMissingDisclosure(hook.evaluate(missingPhrase)), "Should block without WILL DELETE")

            let missingCount = DeletionRequest(
                targets: [target, target.deletingLastPathComponent().appendingPathComponent("two.dmg")],
                totalBytes: 2048,
                explicitDisclosureStatement: "This WILL DELETE selected items",
                userPermissionGranted: true
            )
            runner.expect(isMissingDisclosure(hook.evaluate(missingCount)), "Should block without exact count")

            let valid = DeletionRequest(
                targets: [target],
                totalBytes: 1024,
                explicitDisclosureStatement: "This WILL DELETE 1 item (1 KB).",
                userPermissionGranted: true
            )
            runner.expectEqual(hook.evaluate(valid), .allow)
        }

        await runner.test("SafetyAudit: SafeTrashExecutor enforces unlock, disclosure, and records audit entries") {
            let guardEngine = SafetyGuard(homeDirectory: "/Users/testuser")
            let target = URL(fileURLWithPath: "/Users/testuser/Downloads/old.dmg")
            let req = DeletionRequest(
                targets: [target],
                totalBytes: 4096,
                explicitDisclosureStatement: "This action WILL DELETE from current location and WILL MOVE TO TRASH 1 item (4 KB).",
                userPermissionGranted: true
            )

            let mockBox = CallBox()
            // Must throw while locked without calling trashOperation.
            do {
                _ = try SafeTrashExecutor.execute(request: req, itemSizes: [4096], using: guardEngine) { url in
                    mockBox.record(url)
                    return URL(fileURLWithPath: "/Users/testuser/.Trash/\(url.lastPathComponent)")
                }
                runner.fail("Expected execute to throw while Read-Only")
            } catch SafetyGuardError.readOnlyModeActive {
                // Expected
            }
            runner.expectEqual(mockBox.urls.count, 0, "Trash operation must NOT run while locked")

            // Unlock -> must execute and log authorizedMoveToTrash + movedToTrash.
            guardEngine.unlockMoveToTrashMode()
            let result = try SafeTrashExecutor.execute(request: req, itemSizes: [4096], using: guardEngine) { url in
                mockBox.record(url)
                return URL(fileURLWithPath: "/Users/testuser/.Trash/\(url.lastPathComponent)")
            }
            runner.expectEqual(mockBox.urls, [target])
            runner.expectEqual(result.succeeded.count, 1)
            runner.expectEqual(result.failed.count, 0)
            runner.expectEqual(result.totalReclaimedBytes, 4096)

            let outcomes = guardEngine.auditLog.map(\.outcome)
            runner.expect(outcomes.contains(.modeChanged))
            runner.expect(outcomes.contains(.authorizedMoveToTrash))
            runner.expect(outcomes.contains(.movedToTrash))

            // Locking again restores protection.
            guardEngine.lockReadOnlyMode()
            runner.expectEqual(guardEngine.mode, .readOnlyLocked)
            runner.expect(!guardEngine.isDeletionEnabled)
        }
    }

    private final class CallBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [URL] = []
        func record(_ url: URL) {
            lock.lock()
            stored.append(url)
            lock.unlock()
        }
        var urls: [URL] {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    private static func isMissingDisclosure(_ verdict: HookVerdict) -> Bool {
        if case .block(let outcome, _) = verdict {
            return outcome == .blockedMissingDisclosure
        }
        return false
    }

    private static func stripSwiftComments(_ source: String) -> String {
        var result = ""
        var inBlockComment = false
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let str = String(line)
            var idx = str.startIndex
            var cleaned = ""
            while idx < str.endIndex {
                let next = str.index(after: idx)
                if inBlockComment {
                    if str[idx] == "*" && next < str.endIndex && str[next] == "/" {
                        inBlockComment = false
                        idx = str.index(after: next)
                    } else {
                        idx = next
                    }
                    continue
                }
                if str[idx] == "/" && next < str.endIndex && str[next] == "/" {
                    break
                }
                if str[idx] == "/" && next < str.endIndex && str[next] == "*" {
                    inBlockComment = true
                    idx = str.index(after: next)
                    continue
                }
                cleaned.append(str[idx])
                idx = next
            }
            result.append(cleaned)
            result.append("\n")
        }
        return result
    }
}

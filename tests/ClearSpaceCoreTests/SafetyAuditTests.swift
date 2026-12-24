import Foundation
import ClearSpaceCore

enum SafetyAuditTests {
    static func runAll(in runner: TestHarness) async {
        await runner.test("SafetyAudit: zero destructive APIs in Sources/") {
            let projectRoot = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            let sourcesURL = projectRoot.appendingPathComponent("Sources")

            runner.expect(FileManager.default.fileExists(atPath: sourcesURL.path), "Sources directory must exist")

            let forbiddenPatterns = [
                ".removeItem(",
                ".trashItem(",
                "Darwin.unlink(",
                "unlink(",
                "rmdir(",
                "truncate(",
                "rm -rf",
            ]

            let enumerator = FileManager.default.enumerator(
                at: sourcesURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )

            var checkedFiles = 0
            var violations: [String] = []

            while let fileURL = enumerator?.nextObject() as? URL {
                guard fileURL.pathExtension == "swift" else { continue }
                checkedFiles += 1
                let raw = try String(contentsOf: fileURL, encoding: .utf8)
                let stripped = stripSwiftComments(raw)

                for pattern in forbiddenPatterns {
                    if stripped.contains(pattern) {
                        let relative = fileURL.path.replacingOccurrences(of: projectRoot.path + "/", with: "")
                        violations.append("\(relative): contains forbidden API '\(pattern)'")
                    }
                }
            }

            runner.expect(checkedFiles > 0, "Expected to audit Swift files in Sources/")
            runner.expect(violations.isEmpty, "Found forbidden destructive APIs:\n\(violations.joined(separator: "\n"))")
        }

        await runner.test("SafetyAudit: SafetyGuard is locked in Phase 1 read-only mode") {
            let guardEngine = SafetyGuard(homeDirectory: "/Users/testuser")
            runner.expectEqual(guardEngine.mode, .readOnlyLocked)
            runner.expect(!guardEngine.isDeletionEnabled, "Deletion must be disabled")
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

        await runner.test("SafetyAudit: protected system and hook paths are blocked") {
            let guardEngine = SafetyGuard(homeDirectory: "/Users/testuser")
            let protectedTargets = [
                "/",
                "/System/Library/Frameworks",
                "/usr/bin",
                "/Users/testuser",
                "/Users/testuser/Library",
                "/Users/Mati/Documents/Cleanup/.agents/hooks/deletion_guard.py",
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

import Foundation
import ClearSpaceCore

enum JunkClassificationTests {
    static func runAll(in runner: TestHarness) async {
        await runner.test("JunkClassifier: app caches are classified as safe") {
            let url = URL(fileURLWithPath: "/Users/testuser/Library/Caches/com.example/data.bin")
            let result = JunkClassifier.classify(url: url, isDirectory: false, sizeBytes: 5_000_000)
            runner.expectEqual(result?.category, .appCaches)
            runner.expectEqual(result?.safety, .highConfidenceSafe)
        }

        await runner.test("JunkClassifier: developer artifacts classified accurately") {
            let derived = URL(fileURLWithPath: "/Users/testuser/Library/Developer/Xcode/DerivedData/MyApp-abc")
            let derivedResult = JunkClassifier.classify(url: derived, isDirectory: true, sizeBytes: 500_000_000)
            runner.expectEqual(derivedResult?.category, .developerArtifacts)
            runner.expectEqual(derivedResult?.safety, .highConfidenceSafe)

            let nodeModules = URL(fileURLWithPath: "/Users/testuser/Projects/web/node_modules")
            let nmResult = JunkClassifier.classify(url: nodeModules, isDirectory: true, sizeBytes: 250_000_000)
            runner.expectEqual(nmResult?.category, .developerArtifacts)
            runner.expectEqual(nmResult?.safety, .reviewRecommended)

            let pycache = URL(fileURLWithPath: "/Users/testuser/Projects/api/__pycache__")
            let pyResult = JunkClassifier.classify(url: pycache, isDirectory: true, sizeBytes: 1_000_000)
            runner.expectEqual(pyResult?.category, .developerArtifacts)
            runner.expectEqual(pyResult?.safety, .highConfidenceSafe)
        }

        await runner.test("JunkClassifier: logs, .DS_Store, and AppleDouble classified") {
            let logURL = URL(fileURLWithPath: "/Users/testuser/Library/Logs/app.log")
            runner.expectEqual(JunkClassifier.classify(url: logURL, isDirectory: false, sizeBytes: 1024)?.category, .logsAndDiagnostics)

            let dsStore = URL(fileURLWithPath: "/Users/testuser/Documents/.DS_Store")
            runner.expectEqual(JunkClassifier.classify(url: dsStore, isDirectory: false, sizeBytes: 4096)?.category, .tempAndMetadata)

            let appleDouble = URL(fileURLWithPath: "/Users/testuser/Documents/._photo.jpg")
            runner.expectEqual(JunkClassifier.classify(url: appleDouble, isDirectory: false, sizeBytes: 4096)?.category, .tempAndMetadata)
        }

        await runner.test("JunkClassifier: installers and Trash classified for review") {
            let dmg = URL(fileURLWithPath: "/Users/testuser/Downloads/AppInstaller.dmg")
            let dmgResult = JunkClassifier.classify(url: dmg, isDirectory: false, sizeBytes: 120_000_000)
            runner.expectEqual(dmgResult?.category, .installersAndDiskImages)
            runner.expectEqual(dmgResult?.safety, .reviewRecommended)

            let trashItem = URL(fileURLWithPath: "/Users/testuser/.Trash/old.txt")
            let trashResult = JunkClassifier.classify(url: trashItem, isDirectory: false, sizeBytes: 512)
            runner.expectEqual(trashResult?.category, .trash)
            runner.expectEqual(trashResult?.safety, .reviewRecommended)
        }

        await runner.test("JunkClassifier: normal user files and system paths ignored") {
            let normalFiles: [(String, Bool)] = [
                ("/Users/testuser/Documents/report.pdf", false),
                ("/Users/testuser/Pictures/photo.jpg", false),
                ("/Applications/Safari.app", true),
                ("/System/Library/CoreServices/Finder.app", true),
                ("/usr/local/lib/debug.log", false),
            ]
            for (path, isDir) in normalFiles {
                let result = JunkClassifier.classify(url: URL(fileURLWithPath: path), isDirectory: isDir, sizeBytes: 10_000)
                runner.expect(result == nil, "Expected \(path) NOT to be flagged as junk")
            }
        }
    }
}

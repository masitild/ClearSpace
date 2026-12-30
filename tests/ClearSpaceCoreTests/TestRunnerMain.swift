import Foundation
import ClearSpaceCore

final class TestHarness {
    private(set) var passed = 0
    private(set) var failed = 0
    private var currentFailures: [String] = []

    func test(_ name: String, _ body: () async throws -> Void) async {
        currentFailures.removeAll(keepingCapacity: true)
        do {
            try await body()
        } catch {
            currentFailures.append("Thrown error: \(error)")
        }
        if currentFailures.isEmpty {
            passed += 1
            print("PASS  \(name)")
        } else {
            failed += 1
            print("FAIL  \(name)")
            for msg in currentFailures {
                print("      \(msg)")
            }
        }
    }

    func expect(_ condition: Bool, _ message: String = "Assertion failed", file: String = #fileID, line: Int = #line) {
        if !condition {
            currentFailures.append("\(file):\(line) — \(message)")
        }
    }

    func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "", file: String = #fileID, line: Int = #line) {
        if actual != expected {
            let suffix = message.isEmpty ? "" : " (\(message))"
            currentFailures.append("\(file):\(line) — Expected \(expected), got \(actual)\(suffix)")
        }
    }

    func fail(_ message: String, file: String = #fileID, line: Int = #line) {
        currentFailures.append("\(file):\(line) — \(message)")
    }
}

@main
struct ClearSpaceTestRunner {
    static func main() async {
        let runner = TestHarness()
        print("Running ClearSpaceCore test suites...")
        print("------------------------------------")
        await SafetyAuditTests.runAll(in: runner)
        await JunkClassificationTests.runAll(in: runner)
        await DiskScannerTests.runAll(in: runner)
        await NodeFilterEngineTests.runAll(in: runner)
        await TreemapLayoutTests.runAll(in: runner)
        await ScanSnapshotStoreTests.runAll(in: runner)
        await DuplicateDetectorTests.runAll(in: runner)
        await FinderRevealPlannerTests.runAll(in: runner)
        await DiskTreeUpdaterTests.runAll(in: runner)
        await DiskFSEventsWatcherTests.runAll(in: runner)
        await FileSelectionModelTests.runAll(in: runner)
        print("------------------------------------")
        print("Summary: \(runner.passed) passed, \(runner.failed) failed")
        Foundation.exit(runner.failed > 0 ? 1 : 0)
    }
}

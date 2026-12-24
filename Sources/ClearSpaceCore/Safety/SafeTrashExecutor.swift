import Foundation

public struct TrashItemOutcome: Sendable, Equatable {
    public let originalURL: URL
    public let trashedURL: URL?
    public let bytes: Int64
    public let errorMessage: String?

    public init(originalURL: URL, trashedURL: URL?, bytes: Int64, errorMessage: String? = nil) {
        self.originalURL = originalURL
        self.trashedURL = trashedURL
        self.bytes = max(0, bytes)
        self.errorMessage = errorMessage
    }
}

public struct TrashExecutionResult: Sendable {
    public let succeeded: [TrashItemOutcome]
    public let failed: [TrashItemOutcome]
    public let totalReclaimedBytes: Int64

    public init(succeeded: [TrashItemOutcome], failed: [TrashItemOutcome]) {
        self.succeeded = succeeded
        self.failed = failed
        self.totalReclaimedBytes = succeeded.reduce(0) { $0 + $1.bytes }
    }
}

public enum SafeTrashExecutionError: Error, LocalizedError, Sendable, Equatable {
    case containsCloudContent(target: URL, cloudItem: URL)
    case keptDuplicateMissingOrModified(url: URL)
    case keptDuplicateInTargets(url: URL)

    public var errorDescription: String? {
        switch self {
        case .containsCloudContent(let target, let cloudItem):
            return "Blocked: '\(target.lastPathComponent)' contains synced cloud content or an un-downloaded placeholder ('\(cloudItem.path)'). Move or inspect cloud files separately."
        case .keptDuplicateMissingOrModified(let url):
            return "Blocked: the kept duplicate copy ('\(url.path)') is missing or no longer matches the recorded SHA-256 hash. Please rescan duplicates."
        case .keptDuplicateInTargets(let url):
            return "Blocked: refusing to trash the designated kept duplicate copy ('\(url.path)')."
        }
    }
}

/// The ONLY file in `Sources/` permitted to invoke macOS `FileManager.trashItem`.
/// Every execution is strictly gated by `SafetyGuard.authorizeMoveToTrash(_:)`,
/// optional kept-duplicate SHA-256 verification, and cloud-content refusal.
/// Contains ZERO permanent deletion APIs (`removeItem`, `unlink`, `rmdir`, `truncate`).
public enum SafeTrashExecutor {
    public typealias TrashOperation = @Sendable (URL) throws -> URL?

    public static let systemTrashOperation: TrashOperation = { url in
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }

    public static func execute(
        request: DeletionRequest,
        itemSizes: [Int64] = [],
        keepConstraint: DuplicateKeepConstraint? = nil,
        using safetyGuard: SafetyGuard,
        trashOperation: TrashOperation = systemTrashOperation
    ) throws -> TrashExecutionResult {
        // Gatekeeper 1: verify protected paths, explicit "WILL DELETE" disclosure, and unlocked mode FIRST.
        try safetyGuard.authorizeMoveToTrash(request)

        // Gatekeeper 2 (CS-02): when trashing duplicate extras, verify the kept copy still exists and matches SHA-256.
        if let keep = keepConstraint {
            let keepPath = keep.keptURL.standardizedFileURL.path
            if request.targets.contains(where: { $0.standardizedFileURL.path == keepPath }) {
                safetyGuard.recordAudit(
                    SafetyAuditEntry(
                        action: "moveToTrash",
                        targetSummary: keep.keptURL.path,
                        outcome: .blockedStaleDuplicate,
                        reason: "Blocked: designated kept duplicate copy was included in trash targets."
                    )
                )
                throw SafeTrashExecutionError.keptDuplicateInTargets(url: keep.keptURL)
            }
            let verified = (try? DuplicateDetector.verifyKeptCopy(keep)) == true
            if !verified {
                safetyGuard.recordAudit(
                    SafetyAuditEntry(
                        action: "moveToTrash",
                        targetSummary: keep.keptURL.path,
                        outcome: .blockedStaleDuplicate,
                        reason: "Blocked: kept duplicate copy is missing or its SHA-256 hash changed."
                    )
                )
                throw SafeTrashExecutionError.keptDuplicateMissingOrModified(url: keep.keptURL)
            }
        }

        // Gatekeeper 3 (CS-03): refuse to trash any folder containing skipped cloud folders or cloud placeholders.
        for target in request.targets {
            if let cloudItem = CloudDriveClassifier.firstCloudItem(in: target) {
                safetyGuard.recordAudit(
                    SafetyAuditEntry(
                        action: "moveToTrash",
                        targetSummary: target.path,
                        outcome: .blockedCloudContent,
                        reason: "Blocked: target contains cloud-synced folder or undownloaded placeholder '\(cloudItem.path)'."
                    )
                )
                throw SafeTrashExecutionError.containsCloudContent(target: target, cloudItem: cloudItem)
            }
        }

        var succeeded: [TrashItemOutcome] = []
        var failed: [TrashItemOutcome] = []

        for (index, url) in request.targets.enumerated() {
            let size = index < itemSizes.count ? max(0, itemSizes[index]) : 0
            do {
                let trashedURL = try trashOperation(url)
                succeeded.append(TrashItemOutcome(originalURL: url, trashedURL: trashedURL, bytes: size))
                safetyGuard.recordAudit(
                    SafetyAuditEntry(
                        action: "moveToTrash",
                        targetSummary: url.path,
                        outcome: .movedToTrash,
                        reason: "Moved to Trash (\(ByteFormatting.string(from: size)))."
                    )
                )
            } catch {
                failed.append(
                    TrashItemOutcome(
                        originalURL: url,
                        trashedURL: nil,
                        bytes: size,
                        errorMessage: error.localizedDescription
                    )
                )
                safetyGuard.recordAudit(
                    SafetyAuditEntry(
                        action: "moveToTrash",
                        targetSummary: url.path,
                        outcome: .trashFailed,
                        reason: "Failed to move to Trash: \(error.localizedDescription)"
                    )
                )
            }
        }

        return TrashExecutionResult(succeeded: succeeded, failed: failed)
    }
}

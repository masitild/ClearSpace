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

/// The ONLY file in `Sources/` permitted to invoke macOS `FileManager.trashItem`.
/// Every execution is strictly gated by `SafetyGuard.authorizeMoveToTrash(_:)`.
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
        using safetyGuard: SafetyGuard,
        trashOperation: TrashOperation = systemTrashOperation
    ) throws -> TrashExecutionResult {
        // Gatekeeper: verify protected paths, explicit "WILL DELETE" disclosure, and unlocked mode FIRST.
        try safetyGuard.authorizeMoveToTrash(request)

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

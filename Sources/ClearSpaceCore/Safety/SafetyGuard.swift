import Foundation

public enum SafetyMode: String, Sendable, CaseIterable {
    case readOnlyLocked = "Read-Only (Locked)"
}

public enum SafetyOutcome: String, Sendable, Codable {
    case blockedReadOnly
    case blockedProtectedPath
    case blockedMissingDisclosure
}

public enum HookVerdict: Sendable, Equatable {
    case allow
    case block(outcome: SafetyOutcome, reason: String)
}

public enum SafetyGuardError: Error, LocalizedError, Sendable, Equatable {
    case readOnlyModeActive(reason: String)
    case protectedPath(path: String, reason: String)
    case missingExplicitDisclosure(reason: String)

    public var errorDescription: String? {
        switch self {
        case .readOnlyModeActive(let reason):
            return reason
        case .protectedPath(_, let reason):
            return reason
        case .missingExplicitDisclosure(let reason):
            return reason
        }
    }
}

public struct DeletionRequest: Sendable {
    public let targets: [URL]
    public let totalBytes: Int64
    public let explicitDisclosureStatement: String
    public let userPermissionGranted: Bool

    public init(
        targets: [URL],
        totalBytes: Int64,
        explicitDisclosureStatement: String,
        userPermissionGranted: Bool
    ) {
        self.targets = targets
        self.totalBytes = totalBytes
        self.explicitDisclosureStatement = explicitDisclosureStatement
        self.userPermissionGranted = userPermissionGranted
    }
}

public struct SafetyAuditEntry: Identifiable, Sendable, Codable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let action: String
    public let targetSummary: String
    public let outcome: SafetyOutcome
    public let reason: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        action: String,
        targetSummary: String,
        outcome: SafetyOutcome,
        reason: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.action = action
        self.targetSummary = targetSummary
        self.outcome = outcome
        self.reason = reason
    }
}

public protocol DeletionSafetyHook: Sendable {
    var name: String { get }
    var summary: String { get }
    func evaluate(_ request: DeletionRequest) -> HookVerdict
}

public struct ReadOnlyPhaseHook: DeletionSafetyHook {
    public let name = "Read-Only Phase Lock"
    public let summary = "Blocks all file deletions and Trash moves while Phase 1 read-only mode is active."
    public let mode: SafetyMode

    public init(mode: SafetyMode = .readOnlyLocked) {
        self.mode = mode
    }

    public func evaluate(_ request: DeletionRequest) -> HookVerdict {
        guard mode == .readOnlyLocked else {
            return .allow
        }
        return .block(
            outcome: .blockedReadOnly,
            reason: "Deletion blocked: ClearSpace is locked in Phase 1 Read-Only mode. Nothing WILL DELETE or move to Trash."
        )
    }
}

public struct ProtectedSystemPathHook: DeletionSafetyHook {
    public let name = "Protected System Path Guard"
    public let summary = "Prevents deleting OS roots, system folders, user home root, ~/Library root, and safety hook files."

    private let protectedExactPaths: Set<String>
    private let protectedPrefixes: [String]

    public init(homeDirectory: String = NSHomeDirectory()) {
        let normalizedHome = Self.normalizePath(homeDirectory)
        self.protectedExactPaths = Set([
            "/",
            "/Applications",
            "/Library",
            "/Users",
            normalizedHome,
            Self.normalizePath(normalizedHome + "/Library"),
            Self.normalizePath(normalizedHome + "/Documents"),
            Self.normalizePath(normalizedHome + "/Desktop"),
        ])
        self.protectedPrefixes = [
            "/System",
            "/usr",
            "/bin",
            "/sbin",
            "/etc",
            "/var",
            "/private",
            "/Library/Apple",
        ]
    }

    public func isProtected(_ url: URL) -> Bool {
        let path = Self.normalizePath(url.path)
        if protectedExactPaths.contains(path) {
            return true
        }
        for prefix in protectedPrefixes {
            if path == prefix || path.hasPrefix(prefix + "/") {
                return true
            }
        }
        if path.contains("/.agents/hooks") {
            return true
        }
        return false
    }

    public func evaluate(_ request: DeletionRequest) -> HookVerdict {
        for url in request.targets {
            if isProtected(url) {
                let path = Self.normalizePath(url.path)
                return .block(
                    outcome: .blockedProtectedPath,
                    reason: "Deletion blocked: '\(path)' is a protected system or safety-critical path."
                )
            }
        }
        return .allow
    }

    private static func normalizePath(_ path: String) -> String {
        let standardized = (path as NSString).standardizingPath
        if standardized.count > 1 && standardized.hasSuffix("/") {
            return String(standardized.dropLast())
        }
        return standardized
    }
}

public struct ExplicitDisclosureHook: DeletionSafetyHook {
    public let name = "Explicit \"WILL DELETE\" Disclosure"
    public let summary = "Requires explicit user permission and a plain-language disclosure containing \"WILL DELETE\" and the exact item count."

    public init() {}

    public func evaluate(_ request: DeletionRequest) -> HookVerdict {
        let uppercased = request.explicitDisclosureStatement.uppercased()
        let countString = String(request.targets.count)

        guard request.userPermissionGranted else {
            return .block(
                outcome: .blockedMissingDisclosure,
                reason: "Deletion blocked: explicit user permission was not granted."
            )
        }
        guard uppercased.contains("WILL DELETE") else {
            return .block(
                outcome: .blockedMissingDisclosure,
                reason: "Deletion blocked: disclosure statement must explicitly contain \"WILL DELETE\"."
            )
        }
        guard !request.targets.isEmpty, request.explicitDisclosureStatement.contains(countString) else {
            return .block(
                outcome: .blockedMissingDisclosure,
                reason: "Deletion blocked: disclosure statement must state the exact item count (\(request.targets.count))."
            )
        }
        return .allow
    }
}

/// Thread-safe, append-only safety guard coordinating all in-app deletion hooks.
/// Phase 1 locks mode to `.readOnlyLocked` and contains zero destructive filesystem APIs.
public final class SafetyGuard: @unchecked Sendable {
    public let mode: SafetyMode = .readOnlyLocked
    public var isDeletionEnabled: Bool { false }
    public let activeHooks: [any DeletionSafetyHook]

    private let lock = NSLock()
    private var entries: [SafetyAuditEntry] = []
    private let protectedPathHook: ProtectedSystemPathHook

    public init(homeDirectory: String = NSHomeDirectory()) {
        let pathHook = ProtectedSystemPathHook(homeDirectory: homeDirectory)
        self.protectedPathHook = pathHook
        // Check disclosure and protected paths alongside read-only phase lock so policy violations
        // are always clearly diagnosed and logged.
        self.activeHooks = [
            pathHook,
            ExplicitDisclosureHook(),
            ReadOnlyPhaseHook(mode: .readOnlyLocked),
        ]
    }

    public var auditLog: [SafetyAuditEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    public func isProtectedPath(_ url: URL) -> Bool {
        protectedPathHook.isProtected(url)
    }

    /// Evaluates every active safety hook, appends an audit record, and throws in Phase 1.
    public func requestDeletion(_ request: DeletionRequest) throws {
        let targetSummary = summarizeTargets(request.targets)

        for hook in activeHooks {
            switch hook.evaluate(request) {
            case .allow:
                continue
            case .block(let outcome, let reason):
                appendAudit(
                    SafetyAuditEntry(
                        action: "requestDeletion",
                        targetSummary: targetSummary,
                        outcome: outcome,
                        reason: "[\(hook.name)] \(reason)"
                    )
                )
                switch outcome {
                case .blockedReadOnly:
                    throw SafetyGuardError.readOnlyModeActive(reason: reason)
                case .blockedProtectedPath:
                    let path = request.targets.first(where: { protectedPathHook.isProtected($0) })?.path ?? targetSummary
                    throw SafetyGuardError.protectedPath(path: path, reason: reason)
                case .blockedMissingDisclosure:
                    throw SafetyGuardError.missingExplicitDisclosure(reason: reason)
                }
            }
        }

        // Defense-in-depth fallback: Phase 1 must never allow deletion.
        let fallbackReason = "Deletion blocked: Phase 1 enforces strictly read-only mode."
        appendAudit(
            SafetyAuditEntry(
                action: "requestDeletion",
                targetSummary: targetSummary,
                outcome: .blockedReadOnly,
                reason: fallbackReason
            )
        )
        throw SafetyGuardError.readOnlyModeActive(reason: fallbackReason)
    }

    private func appendAudit(_ entry: SafetyAuditEntry) {
        lock.lock()
        defer { lock.unlock() }
        entries.append(entry)
    }

    private func summarizeTargets(_ targets: [URL]) -> String {
        guard let first = targets.first else { return "0 items" }
        if targets.count == 1 {
            return first.path
        }
        return "\(targets.count) items (first: \(first.lastPathComponent))"
    }
}

import Foundation

public enum SafetyMode: String, Sendable, CaseIterable {
    case readOnlyLocked = "Read-Only (Locked)"
    case moveToTrashUnlocked = "Cleanup Mode (Move to Trash)"
}

public enum SafetyOutcome: String, Sendable, Codable {
    case blockedReadOnly
    case blockedProtectedPath
    case blockedMissingDisclosure
    case modeChanged
    case authorizedMoveToTrash
    case movedToTrash
    case trashFailed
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
    public let name = "Read-Only Mode Lock"
    public let summary = "Blocks all Trash moves while ClearSpace is in Read-Only mode. Always starts locked on launch."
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
            reason: "Blocked: ClearSpace is in Read-Only mode. Unlock Cleanup Mode first; nothing WILL DELETE or move to Trash while locked."
        )
    }
}

public struct ProtectedSystemPathHook: DeletionSafetyHook {
    public let name = "Protected System Path Guard"
    public let summary = "Always blocks OS roots, system folders, user home/Library/Documents/Desktop/Downloads roots, and safety hook files — even in Cleanup Mode."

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
            Self.normalizePath(normalizedHome + "/Downloads"),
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
                    reason: "Blocked: '\(path)' is a protected system or safety-critical path."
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
                reason: "Blocked: explicit user permission was not granted."
            )
        }
        guard uppercased.contains("WILL DELETE") else {
            return .block(
                outcome: .blockedMissingDisclosure,
                reason: "Blocked: disclosure statement must explicitly contain \"WILL DELETE\"."
            )
        }
        guard !request.targets.isEmpty, request.explicitDisclosureStatement.contains(countString) else {
            return .block(
                outcome: .blockedMissingDisclosure,
                reason: "Blocked: disclosure statement must state the exact item count (\(request.targets.count))."
            )
        }
        return .allow
    }
}

/// Thread-safe, append-only safety guard coordinating all in-app safety hooks.
/// Always initializes in `.readOnlyLocked` mode; Phase 2 permits opt-in **Move to Trash**
/// ONLY when unlocked explicitly for the current session and confirmed with a "WILL DELETE" disclosure.
public final class SafetyGuard: @unchecked Sendable {
    public let activeHooks: [any DeletionSafetyHook]

    private let lock = NSLock()
    private var currentMode: SafetyMode = .readOnlyLocked
    private var entries: [SafetyAuditEntry] = []
    private let protectedPathHook: ProtectedSystemPathHook
    private let explicitDisclosureHook = ExplicitDisclosureHook()

    public init(homeDirectory: String = NSHomeDirectory()) {
        let pathHook = ProtectedSystemPathHook(homeDirectory: homeDirectory)
        self.protectedPathHook = pathHook
        self.activeHooks = [
            pathHook,
            explicitDisclosureHook,
            ReadOnlyPhaseHook(mode: .readOnlyLocked),
        ]
    }

    public var mode: SafetyMode {
        lock.lock()
        defer { lock.unlock() }
        return currentMode
    }

    public var isDeletionEnabled: Bool {
        mode == .moveToTrashUnlocked
    }

    public var auditLog: [SafetyAuditEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    public func isProtectedPath(_ url: URL) -> Bool {
        protectedPathHook.isProtected(url)
    }

    public func unlockMoveToTrashMode() {
        lock.lock()
        currentMode = .moveToTrashUnlocked
        entries.append(
            SafetyAuditEntry(
                action: "modeChange",
                targetSummary: "Session safety mode",
                outcome: .modeChanged,
                reason: "User unlocked Cleanup Mode (Move to Trash only; resets to Read-Only on restart)."
            )
        )
        lock.unlock()
    }

    public func lockReadOnlyMode() {
        lock.lock()
        currentMode = .readOnlyLocked
        entries.append(
            SafetyAuditEntry(
                action: "modeChange",
                targetSummary: "Session safety mode",
                outcome: .modeChanged,
                reason: "Locked back to Read-Only Safe Mode."
            )
        )
        lock.unlock()
    }

    /// Evaluates every active hook (protected paths, explicit "WILL DELETE" disclosure, and mode lock).
    /// Throws `SafetyGuardError` if any hook blocks the request; logs authorization when all hooks pass.
    public func authorizeMoveToTrash(_ request: DeletionRequest) throws {
        let targetSummary = summarizeTargets(request.targets)
        let snapshotMode = self.mode
        let hooks: [any DeletionSafetyHook] = [
            protectedPathHook,
            explicitDisclosureHook,
            ReadOnlyPhaseHook(mode: snapshotMode),
        ]

        for hook in hooks {
            switch hook.evaluate(request) {
            case .allow:
                continue
            case .block(let outcome, let reason):
                recordAudit(
                    SafetyAuditEntry(
                        action: "authorizeMoveToTrash",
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
                default:
                    throw SafetyGuardError.readOnlyModeActive(reason: reason)
                }
            }
        }

        recordAudit(
            SafetyAuditEntry(
                action: "authorizeMoveToTrash",
                targetSummary: targetSummary,
                outcome: .authorizedMoveToTrash,
                reason: "Authorized Move to Trash (\(request.targets.count) item(s), \(ByteFormatting.string(from: request.totalBytes)))."
            )
        )
    }

    /// Backward-compatible alias for `authorizeMoveToTrash(_:)`.
    public func requestDeletion(_ request: DeletionRequest) throws {
        try authorizeMoveToTrash(request)
    }

    func recordAudit(_ entry: SafetyAuditEntry) {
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

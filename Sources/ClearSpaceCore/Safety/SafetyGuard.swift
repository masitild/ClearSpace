import Darwin
import Foundation

// Call BSD flock(2) directly because Darwin.flock resolves to `struct flock` in Swift.
@_silgen_name("flock")
private func safetyFlock(_ fd: Int32, _ operation: Int32) -> Int32

private func flockRetry(_ fd: Int32, _ operation: Int32) -> Int32 {
    while true {
        let res = safetyFlock(fd, operation)
        if res == 0 || errno != EINTR {
            return res
        }
    }
}

public enum SafetyMode: String, Sendable, CaseIterable {
    case readOnlyLocked = "Read-Only (Locked)"
    case moveToTrashUnlocked = "Cleanup Mode (Move to Trash)"
}

public enum SafetyOutcome: String, Sendable, Codable {
    case blockedReadOnly
    case blockedProtectedPath
    case blockedMissingDisclosure
    case blockedCloudContent
    case blockedStaleDuplicate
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
    public let summary = "Always blocks OS roots, system folders, sensitive user directories (.ssh, Keychains, Mail, Application Support, Pictures/Movies/Music), other users' home folders, and safety hook files — even in Cleanup Mode."

    private let normalizedHomes: Set<String>
    private let protectedExactPaths: Set<String>
    private let protectedPrefixes: [String]
    private let allProtectedTargets: [String]

    public init(homeDirectory: String = NSHomeDirectory()) {
        let literalHome = Self.normalizePath(homeDirectory)
        let resolvedHome = Self.normalizePath(URL(fileURLWithPath: homeDirectory).resolvingSymlinksInPath().path)
        let homes = Set([literalHome, resolvedHome])
        self.normalizedHomes = homes

        var exact: Set<String> = [
            Self.normalizePath("/"),
            Self.normalizePath("/Applications"),
            Self.normalizePath("/Library"),
            Self.normalizePath("/Users"),
            Self.normalizePath("/Volumes"),
        ]
        var prefixes: [String] = [
            Self.normalizePath("/System"),
            Self.normalizePath("/usr"),
            Self.normalizePath("/bin"),
            Self.normalizePath("/sbin"),
            Self.normalizePath("/etc"),
            Self.normalizePath("/var"),
            Self.normalizePath("/private"),
            Self.normalizePath("/Library/Apple"),
        ]

        for home in homes {
            exact.insert(home)
            exact.insert(Self.normalizePath(home + "/Library"))
            exact.insert(Self.normalizePath(home + "/Library/Application Support"))
            exact.insert(Self.normalizePath(home + "/Documents"))
            exact.insert(Self.normalizePath(home + "/Desktop"))
            exact.insert(Self.normalizePath(home + "/Downloads"))
            exact.insert(Self.normalizePath(home + "/Pictures"))
            exact.insert(Self.normalizePath(home + "/Movies"))
            exact.insert(Self.normalizePath(home + "/Music"))

            for sub in [
                "/.ssh",
                "/.gnupg",
                "/.aws",
                "/Library/Keychains",
                "/Library/Mail",
                "/Library/Messages",
                "/Library/Calendars",
                "/Library/Contacts",
                "/Library/Passwords",
            ] {
                prefixes.append(Self.normalizePath(home + sub))
            }
        }

        // Deduplicate while keeping order stable.
        var seen = Set<String>()
        let uniquePrefixes = prefixes.filter { seen.insert($0).inserted }

        self.protectedExactPaths = exact
        self.protectedPrefixes = uniquePrefixes
        self.allProtectedTargets = Array(exact.union(uniquePrefixes)).filter { $0 != "/" }
    }

    public func isProtected(_ url: URL) -> Bool {
        let rawPath = Self.normalizePath(url.path)
        let resolvedPath = Self.normalizePath(url.resolvingSymlinksInPath().path)
        if isProtectedNormalized(rawPath) || isProtectedNormalized(resolvedPath) {
            return true
        }
        // Protect any directory that directly contains a `.agents/hooks` safety hook directory/config.
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            let hooksDir = url.appendingPathComponent(".agents/hooks")
            let hooksFile = url.appendingPathComponent(".agents/hooks.json")
            if fm.fileExists(atPath: hooksDir.path) || fm.fileExists(atPath: hooksFile.path) {
                return true
            }
        }
        return false
    }

    private func isProtectedNormalized(_ path: String) -> Bool {
        if protectedExactPaths.contains(path) {
            return true
        }
        for prefix in protectedPrefixes {
            if path == prefix || path.hasPrefix(prefix + "/") {
                return true
            }
        }
        // Block any ancestor directory of a protected system or user path.
        if path != "/" {
            let pathWithSlash = path + "/"
            for protected in allProtectedTargets {
                if protected.hasPrefix(pathWithSlash) {
                    return true
                }
            }
        }
        // Protect other users' home folders under /Users/.
        if path.hasPrefix("/users/") {
            let userHomes = normalizedHomes.filter { $0.hasPrefix("/users/") }
            if userHomes.isEmpty {
                return true
            }
            let inOwnHome = userHomes.contains { path == $0 || path.hasPrefix($0 + "/") }
            if !inOwnHome {
                return true
            }
        }
        if path.hasSuffix("/.agents") || path.contains("/.agents/") {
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
        let trimmed = (standardized.count > 1 && standardized.hasSuffix("/"))
            ? String(standardized.dropLast())
            : standardized
        return trimmed.precomposedStringWithCanonicalMapping.lowercased()
    }
}

public struct ExplicitDisclosureHook: DeletionSafetyHook {
    public let name = "Explicit \"WILL DELETE\" Disclosure"
    public let summary = "Requires explicit user permission and a plain-language disclosure containing \"WILL DELETE\" and the exact item count."

    public init() {}

    public func evaluate(_ request: DeletionRequest) -> HookVerdict {
        let statement = request.explicitDisclosureStatement
        guard request.userPermissionGranted else {
            return .block(
                outcome: .blockedMissingDisclosure,
                reason: "Blocked: explicit user permission was not granted."
            )
        }
        let hasWillDelete = statement.range(
            of: #"\bwill\s+delete\b"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
        guard hasWillDelete else {
            return .block(
                outcome: .blockedMissingDisclosure,
                reason: "Blocked: disclosure statement must explicitly contain \"WILL DELETE\"."
            )
        }
        let countPattern = #"(?<!\d)"# + String(request.targets.count) + #"(?!\d)"#
        let hasExactCount = !request.targets.isEmpty
            && statement.range(of: countPattern, options: .regularExpression) != nil
        guard hasExactCount else {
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
/// When initialized with `auditLogURL`, audit entries are appended to a JSONL file using `flock`
/// so Trash history persists across restarts and can be inspected by `ClearSpaceMCP`.
public final class SafetyGuard: @unchecked Sendable {
    public let activeHooks: [any DeletionSafetyHook]
    public let auditLogURL: URL?

    private let lock = NSLock()
    private var currentMode: SafetyMode = .readOnlyLocked
    private var entries: [SafetyAuditEntry] = []
    private let protectedPathHook: ProtectedSystemPathHook
    private let explicitDisclosureHook = ExplicitDisclosureHook()

    public static func defaultAppSupportDirectoryURL() -> URL {
        if let customDir = ProcessInfo.processInfo.environment["CLEARSPACE_APP_SUPPORT_DIR"], !customDir.isEmpty {
            let expanded = (customDir as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("ClearSpace", isDirectory: true).standardizedFileURL
    }

    public static func defaultAuditLogURL() -> URL {
        if let customPath = ProcessInfo.processInfo.environment["CLEARSPACE_AUDIT_LOG_PATH"], !customPath.isEmpty {
            let expanded = (customPath as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        return defaultAppSupportDirectoryURL().appendingPathComponent("safety-audit.jsonl")
    }

    public init(homeDirectory: String = NSHomeDirectory(), auditLogURL: URL? = nil) {
        let pathHook = ProtectedSystemPathHook(homeDirectory: homeDirectory)
        self.protectedPathHook = pathHook
        self.auditLogURL = auditLogURL?.standardizedFileURL
        self.activeHooks = [
            pathHook,
            explicitDisclosureHook,
            ReadOnlyPhaseHook(mode: .readOnlyLocked),
        ]
        if let url = self.auditLogURL {
            self.entries = Self.loadPersistedEntries(from: url)
        }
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
        let inMemory = entries
        let logURL = auditLogURL
        lock.unlock()
        guard let logURL else {
            return inMemory
        }
        let persisted = Self.loadPersistedEntries(from: logURL)
        if persisted.isEmpty {
            return inMemory
        }
        // Merge persisted entries with any unpersisted in-memory entries (deduplicated by ID).
        var merged = persisted
        var seenIDs = Set(persisted.map(\.id))
        for item in inMemory where seenIDs.insert(item.id).inserted {
            merged.append(item)
        }
        return merged.sorted { $0.timestamp < $1.timestamp }
    }

    public func isProtectedPath(_ url: URL) -> Bool {
        protectedPathHook.isProtected(url)
    }

    public func unlockMoveToTrashMode() {
        lock.lock()
        currentMode = .moveToTrashUnlocked
        let entry = SafetyAuditEntry(
            action: "modeChange",
            targetSummary: "Session safety mode",
            outcome: .modeChanged,
            reason: "User unlocked Cleanup Mode (Move to Trash only; resets to Read-Only on restart)."
        )
        entries.append(entry)
        if let logURL = auditLogURL {
            Self.appendPersistedEntry(entry, to: logURL)
        }
        lock.unlock()
    }

    public func lockReadOnlyMode() {
        lock.lock()
        currentMode = .readOnlyLocked
        let entry = SafetyAuditEntry(
            action: "modeChange",
            targetSummary: "Session safety mode",
            outcome: .modeChanged,
            reason: "Locked back to Read-Only Safe Mode."
        )
        entries.append(entry)
        if let logURL = auditLogURL {
            Self.appendPersistedEntry(entry, to: logURL)
        }
        lock.unlock()
    }

    /// Evaluates every active hook without logging `.authorizedMoveToTrash`.
    /// Used by `SafeTrashExecutor` so Gatekeepers 2 and 3 run before authorization is logged.
    func validateRequestWithoutAuthorizing(_ request: DeletionRequest) throws {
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
    }

    /// Evaluates every active hook (protected paths, explicit "WILL DELETE" disclosure, and mode lock).
    /// Throws `SafetyGuardError` if any hook blocks the request; logs authorization when all hooks pass.
    public func authorizeMoveToTrash(_ request: DeletionRequest) throws {
        try validateRequestWithoutAuthorizing(request)
        let targetSummary = summarizeTargets(request.targets)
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
        entries.append(entry)
        if let logURL = auditLogURL {
            Self.appendPersistedEntry(entry, to: logURL)
        }
        lock.unlock()
    }

    private static func loadPersistedEntries(from url: URL) -> [SafetyAuditEntry] {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return [] }
        defer {
            _ = flockRetry(fd, LOCK_UN)
            Darwin.close(fd)
        }
        guard flockRetry(fd, LOCK_SH) == 0 else { return [] }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try? handle.readToEnd(), !data.isEmpty,
              let text = String(data: data, encoding: .utf8)
        else {
            return []
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var loaded: [SafetyAuditEntry] = []
        for line in text.split(whereSeparator: \.isNewline) {
            guard let lineData = line.data(using: .utf8),
                  let entry = try? decoder.decode(SafetyAuditEntry.self, from: lineData)
            else {
                continue
            }
            loaded.append(entry)
        }
        return loaded
    }

    private static func appendPersistedEntry(_ entry: SafetyAuditEntry, to url: URL) {
        let parent = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var lineData = try? encoder.encode(entry) else { return }
        lineData.append(0x0A) // newline

        let fd = Darwin.open(url.path, O_CREAT | O_APPEND | O_WRONLY | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return }
        defer {
            _ = flockRetry(fd, LOCK_UN)
            Darwin.close(fd)
        }
        guard flockRetry(fd, LOCK_EX) == 0 else { return }

        var writeSucceeded = true
        lineData.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let wrote = Darwin.write(fd, base.advanced(by: totalWritten), rawBuffer.count - totalWritten)
                if wrote < 0 {
                    if errno == EINTR {
                        continue
                    }
                    writeSucceeded = false
                    break
                }
                if wrote == 0 {
                    writeSucceeded = false
                    break
                }
                totalWritten += wrote
            }
        }
        if writeSucceeded {
            _ = Darwin.fsync(fd)
        }
    }

    private func summarizeTargets(_ targets: [URL]) -> String {
        guard let first = targets.first else { return "0 items" }
        if targets.count == 1 {
            return first.path
        }
        return "\(targets.count) items (first: \(first.lastPathComponent))"
    }
}

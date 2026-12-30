import ClearSpaceCore
import Foundation

private enum MCPValidationError: Error, LocalizedError {
    case invalidParameter(String, String)

    var errorDescription: String? {
        switch self {
        case .invalidParameter(let name, let message):
            return "Invalid parameter '\(name)': \(message)"
        }
    }
}

/// Strictly read-only MCP (Model Context Protocol) server over stdio.
/// Exposes ClearSpace disk analysis, filtering, safety status, and junk detection tools.
/// Contains zero destructive filesystem APIs.
actor MCPServer {
    private let scanner = DiskScanner()
    private let duplicateDetector = DuplicateDetector()
    private let safetyGuard = SafetyGuard(auditLogURL: SafetyGuard.defaultAuditLogURL())
    private let snapshotStore: ScanSnapshotStore
    private let appSnapshotStore: ScanSnapshotStore?
    private let sharesAppSnapshots: Bool
    private let defaultMaxSnapshotAgeSeconds: TimeInterval
    private let maxCacheEntries = 8
    private var scanCache: [String: (result: ScanResult, capturedAt: Date)] = [:]
    private var scanCacheOrder: [String] = []

    private let serverName = "clearspace-mcp"
    private let serverVersion = ClearSpaceVersion.current
    private let defaultProtocolVersion = "2024-11-05"
    private let supportedProtocolVersions: Set<String> = ["2024-11-05"]

    init() {
        let env = ProcessInfo.processInfo.environment
        if let customDir = env["CLEARSPACE_SNAPSHOT_DIR"], !customDir.isEmpty {
            let expanded = (customDir as NSString).expandingTildeInPath
            self.snapshotStore = ScanSnapshotStore(directoryURL: URL(fileURLWithPath: expanded))
            self.appSnapshotStore = nil
            self.sharesAppSnapshots = false
        } else {
            // MCP writes ALWAYS stay isolated in mcp-snapshots/; opt-in app sharing is read-only.
            self.snapshotStore = ScanSnapshotStore(directoryURL: ScanSnapshotStore.defaultMCPDirectoryURL())
            if let shareFlag = env["CLEARSPACE_MCP_SHARE_APP_SNAPSHOTS"],
               ["1", "true", "yes"].contains(shareFlag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            {
                self.appSnapshotStore = ScanSnapshotStore(directoryURL: ScanSnapshotStore.defaultDirectoryURL())
                self.sharesAppSnapshots = true
            } else {
                self.appSnapshotStore = nil
                self.sharesAppSnapshots = false
            }
        }

        if let rawAge = env["CLEARSPACE_MCP_MAX_SNAPSHOT_AGE_SECONDS"],
           let parsed = Double(rawAge), parsed.isFinite, parsed >= 0
        {
            self.defaultMaxSnapshotAgeSeconds = min(parsed, 31_536_000)
        } else {
            self.defaultMaxSnapshotAgeSeconds = 3_600
        }
    }

    func handleRequest(_ request: JSONRPCRequest) async -> JSONRPCResponse? {
        // Notifications have no `id` and must NOT produce a response.
        guard let id = request.id else {
            return nil
        }

        switch request.method {
        case "initialize":
            let requested = request.params?["protocolVersion"]?.stringValue
            let negotiated = (requested != nil && supportedProtocolVersions.contains(requested!))
                ? requested!
                : defaultProtocolVersion
            let result: JSONValue = .object([
                "protocolVersion": .string(negotiated),
                "capabilities": .object([
                    "tools": .object([:]),
                    "resources": .object([:]),
                ]),
                "serverInfo": .object([
                    "name": .string(serverName),
                    "version": .string(serverVersion),
                ]),
                "instructions": .string(
                    "ClearSpace MCP is strictly read-only. Nothing can be deleted or modified. " +
                    "Use scan_hotspots, scan_directory, list_snapshots, list_largest_items, find_not_needed_files, " +
                    "find_duplicate_files, get_space_breakdown, get_volume_status, and get_safety_status " +
                    "to answer questions about macOS disk usage."
                ),
            ])
            return .success(id: id, result: result)

        case "ping":
            return .success(id: id, result: .object([:]))

        case "resources/list":
            return .success(id: id, result: listResources())

        case "resources/read":
            return handleReadResource(id: id, params: request.params)

        case "tools/list":
            return .success(id: id, result: listTools())

        case "tools/call":
            return await handleCallTool(id: id, params: request.params)

        default:
            return .failure(id: id, code: -32601, message: "Method not found: \(request.method)")
        }
    }

    // MARK: - Resources

    private func listResources() -> JSONValue {
        .object([
            "resources": .array([
                .object([
                    "uri": .string("clearspace://volume/status"),
                    "name": .string("Volume Disk Status"),
                    "description": .string("Current macOS boot volume capacity, used space, and free space."),
                    "mimeType": .string("application/json"),
                ]),
                .object([
                    "uri": .string("clearspace://safety/policy"),
                    "name": .string("Safety Policy & Active Hooks"),
                    "description": .string("ClearSpace SafetyGuard read-only lock, active hooks, and audit log."),
                    "mimeType": .string("application/json"),
                ]),
            ])
        ])
    }

    private func handleReadResource(id: JSONValue, params: JSONValue?) -> JSONRPCResponse {
        guard let uri = params?["uri"]?.stringValue else {
            return .failure(id: id, code: -32602, message: "Missing required parameter: uri")
        }

        let payload: JSONValue
        switch uri {
        case "clearspace://volume/status":
            do {
                payload = try volumeStatusJSON(path: "/")
            } catch {
                return .failure(id: id, code: -32603, message: "Failed to read volume status: \(error.localizedDescription)")
            }
        case "clearspace://safety/policy":
            payload = safetyStatusJSON(checkPath: nil)
        default:
            return .failure(id: id, code: -32002, message: "Unknown resource URI: \(uri)")
        }

        let text = MCPResponseBuilder.encodeCompactJSON(payload) ?? "{}"
        return .success(
            id: id,
            result: .object([
                "contents": .array([
                    .object([
                        "uri": .string(uri),
                        "mimeType": .string("application/json"),
                        "text": .string(text),
                    ])
                ])
            ])
        )
    }

    // MARK: - Tools

    private func readOnlyAnnotations() -> JSONValue {
        .object([
            "readOnlyHint": .bool(true),
            "destructiveHint": .bool(false),
            "idempotentHint": .bool(true),
            "openWorldHint": .bool(false),
        ])
    }

    private func listTools() -> JSONValue {
        let tools: [JSONValue] = [
            .object([
                "name": .string("get_volume_status"),
                "description": .string("Return macOS volume total, used, and available disk space plus read-only safety mode."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "path": .object([
                            "type": .string("string"),
                            "description": .string("Optional path on the target volume (default: '/')."),
                        ])
                    ]),
                ]),
                "annotations": readOnlyAnnotations(),
            ]),
            .object([
                "name": .string("get_safety_status"),
                "description": .string("Return active ClearSpace SafetyGuard hooks, read-only lock status, audit log, and optional protected-path check."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "check_path": .object([
                            "type": .string("string"),
                            "description": .string("Optional path to test against ProtectedSystemPathHook."),
                        ])
                    ]),
                ]),
                "annotations": readOnlyAnnotations(),
            ]),
            .object([
                "name": .string("scan_hotspots"),
                "description": .string("Fast read-only scan of high-value macOS cleanup hotspots (Downloads, Caches, Xcode DerivedData/Archives, Simulator Caches, Logs, Crash Reports, Trash, iOS Backups) without walking unrelated user documents."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "home_directory": .object(["type": .string("string"), "description": .string("Optional home directory override (default: '~').")]),
                        "exclude_cloud_drives": .object(["type": .string("boolean"), "description": .string("Skip cloud-sync folders and un-downloaded placeholders (default: true).")]),
                        "top_items_limit": .object(["type": .string("integer"), "description": .string("Number of largest hotspots to return (default: 15, max: 50).")]),
                    ]),
                ]),
                "annotations": readOnlyAnnotations(),
            ]),
            .object([
                "name": .string("scan_directory"),
                "description": .string("Read-only scan of a directory (default: home folder '~'). Caches the scan result for fast follow-up queries."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "path": .object([
                            "type": .string("string"),
                            "description": .string("Directory path to scan. Supports '~' expansion."),
                        ]),
                        "force_rescan": .object([
                            "type": .string("boolean"),
                            "description": .string("Ignore cached scan result and re-scan from disk (default: false)."),
                        ]),
                        "top_items_limit": .object([
                            "type": .string("integer"),
                            "description": .string("Number of largest immediate children to include (default: 15, max: 100)."),
                        ]),
                        "exclude_cloud_drives": .object([
                            "type": .string("boolean"),
                            "description": .string("Skip cloud-sync folders (iCloud, Google Drive, OneDrive, Dropbox, etc.) and un-downloaded placeholders (default: true)."),
                        ]),
                        "max_depth": .object([
                            "type": .string("integer"),
                            "description": .string("Optional Quick Scan depth (1–64) that keeps only upper folder levels in the tree while summing deeper sizes rapidly. Omit for full deep scan."),
                        ]),
                        "max_age_seconds": .object([
                            "type": .string("number"),
                            "description": .string("Optional maximum snapshot age in seconds before rescanning (default: 3600)."),
                        ]),
                    ]),
                ]),
                "annotations": readOnlyAnnotations(),
            ]),
            .object([
                "name": .string("list_largest_items"),
                "description": .string("List largest items under a scanned directory with optional filters by category, size, file format, search text, or not-needed status."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "path": .object(["type": .string("string"), "description": .string("Directory path (default: '~').")]),
                        "category": .object([
                            "type": .string("string"),
                            "enum": .array(FileCategory.allCases.map { .string($0.rawValue) }),
                            "description": .string("Optional FileCategory filter."),
                        ]),
                        "min_size_mb": .object(["type": .string("number"), "description": .string("Minimum item size in MB.")]),
                        "max_size_mb": .object(["type": .string("number"), "description": .string("Maximum item size in MB (> 0).")]),
                        "extensions": .object([
                            "type": .string("array"),
                            "items": .object(["type": .string("string")]),
                            "description": .string("Optional file extensions to include (e.g. ['dmg', 'mp4', 'zip'])."),
                        ]),
                        "only_not_needed": .object(["type": .string("boolean"), "description": .string("If true, only include items classified as potentially unnecessary.")]),
                        "junk_category": .object([
                            "type": .string("string"),
                            "enum": .array(JunkCategory.allCases.map { .string($0.rawValue) }),
                            "description": .string("Optional JunkCategory filter."),
                        ]),
                        "search": .object(["type": .string("string"), "description": .string("Optional case-insensitive filename or path substring.")]),
                        "scope": .object([
                            "type": .string("string"),
                            "enum": .array([.string("current_folder"), .string("all_matching_files")]),
                            "description": .string("'current_folder' or 'all_matching_files' (default: 'all_matching_files')."),
                        ]),
                        "limit": .object(["type": .string("integer"), "description": .string("Maximum items to return (default: 25, max: 200).")]),
                        "exclude_cloud_drives": .object(["type": .string("boolean"), "description": .string("Skip cloud-sync folders (default: true).")]),
                        "max_age_seconds": .object(["type": .string("number"), "description": .string("Maximum snapshot age in seconds before rescanning (default: 3600).")]),
                        "force_rescan": .object(["type": .string("boolean"), "description": .string("Force a fresh scan (default: false).")]),
                    ]),
                ]),
                "annotations": readOnlyAnnotations(),
            ]),
            .object([
                "name": .string("find_not_needed_files"),
                "description": .string("Find potentially unnecessary files (caches, dev build artifacts, logs, installers, Trash, temp/metadata clutter) grouped by category without double-counting."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "path": .object(["type": .string("string"), "description": .string("Directory path (default: '~').")]),
                        "junk_category": .object([
                            "type": .string("string"),
                            "enum": .array(JunkCategory.allCases.map { .string($0.rawValue) }),
                            "description": .string("Optional single JunkCategory to focus on."),
                        ]),
                        "items_per_group": .object(["type": .string("integer"), "description": .string("Max items returned per category (default: 15, max: 100).")]),
                        "exclude_cloud_drives": .object(["type": .string("boolean"), "description": .string("Skip cloud-sync folders (default: true).")]),
                        "max_age_seconds": .object(["type": .string("number"), "description": .string("Maximum snapshot age in seconds before rescanning (default: 3600).")]),
                        "force_rescan": .object(["type": .string("boolean"), "description": .string("Force a fresh scan (default: false).")]),
                    ]),
                ]),
                "annotations": readOnlyAnnotations(),
            ]),
            .object([
                "name": .string("get_space_breakdown"),
                "description": .string("Return disk space breakdown by FileCategory and top file formats (extensions) for a directory."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "path": .object(["type": .string("string"), "description": .string("Directory path (default: '~').")]),
                        "extensions_limit": .object(["type": .string("integer"), "description": .string("Number of top extensions to return (default: 20, max: 100).")]),
                        "exclude_cloud_drives": .object(["type": .string("boolean"), "description": .string("Skip cloud-sync folders (default: true).")]),
                        "max_age_seconds": .object(["type": .string("number"), "description": .string("Maximum snapshot age in seconds before rescanning (default: 3600).")]),
                        "force_rescan": .object(["type": .string("boolean"), "description": .string("Force a fresh scan (default: false).")]),
                    ]),
                ]),
                "annotations": readOnlyAnnotations(),
            ]),
            .object([
                "name": .string("list_snapshots"),
                "description": .string("List persistent scan snapshots available to ClearSpaceMCP. By default MCP uses an isolated store; set CLEARSPACE_MCP_SHARE_APP_SNAPSHOTS=1 to opt into reading ClearSpaceApp snapshots."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([:]),
                ]),
                "annotations": readOnlyAnnotations(),
            ]),
            .object([
                "name": .string("find_duplicate_files"),
                "description": .string("Detect byte-for-byte duplicate files using exact size, hardlink deduplication, partial hash, and full streaming SHA-256 verification (strictly read-only; excludes Trash)."),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "path": .object(["type": .string("string"), "description": .string("Directory path (default: '~').")]),
                        "min_size_kb": .object(["type": .string("integer"), "description": .string("Minimum file size in KB to consider (default: 100, range: 1–1000000000).")]),
                        "skip_inside_packages": .object(["type": .string("boolean"), "description": .string("Skip internal files inside .app/.framework bundles (default: true).")]),
                        "limit": .object(["type": .string("integer"), "description": .string("Maximum duplicate groups to return (default: 25, max: 200).")]),
                        "exclude_cloud_drives": .object(["type": .string("boolean"), "description": .string("Skip cloud-sync folders (default: true).")]),
                        "max_age_seconds": .object(["type": .string("number"), "description": .string("Maximum snapshot age in seconds before rescanning (default: 3600).")]),
                        "force_rescan": .object(["type": .string("boolean"), "description": .string("Force a fresh directory scan (default: false).")]),
                    ]),
                ]),
                "annotations": readOnlyAnnotations(),
            ]),
        ]

        return .object(["tools": .array(tools)])
    }

    private func handleCallTool(id: JSONValue, params: JSONValue?) async -> JSONRPCResponse {
        guard let name = params?["name"]?.stringValue else {
            return .failure(id: id, code: -32602, message: "Missing required parameter: name")
        }
        let args: JSONValue
        if let rawArgs = params?["arguments"], rawArgs != .null {
            guard case .object = rawArgs else {
                return .failure(id: id, code: -32602, message: "Invalid 'arguments': expected a JSON object")
            }
            args = rawArgs
        } else {
            args = .object([:])
        }

        do {
            let result: JSONValue
            switch name {
            case "get_volume_status":
                let path = try parseOptionalString(args, key: "path") ?? "/"
                result = MCPResponseBuilder.toolJSONResult(try volumeStatusJSON(path: path))

            case "get_safety_status":
                let checkPath = try parseOptionalString(args, key: "check_path")
                result = MCPResponseBuilder.toolJSONResult(safetyStatusJSON(checkPath: checkPath))

            case "scan_hotspots":
                let rawHome = try parseOptionalString(args, key: "home_directory") ?? "~"
                let homePath = resolveURL(rawHome).path
                let excludeCloud = try parseOptionalBool(args, key: "exclude_cloud_drives") ?? true
                let limit = try parseBoundedInt(args, key: "top_items_limit", defaultValue: 15, minValue: 1, maxValue: 50)
                let options = ScanOptions(excludeCloudDrives: excludeCloud, maxDepth: nil)
                let scan = try await scanner.scanHotspots(homeDirectory: homePath, options: options)
                result = MCPResponseBuilder.toolJSONResult(
                    scanSummaryJSON(scan, topItemsLimit: limit, fromSnapshot: false, capturedAt: Date())
                )

            case "scan_directory":
                let rawPath = try parseOptionalString(args, key: "path") ?? "~"
                let force = try parseOptionalBool(args, key: "force_rescan") ?? false
                let limit = try parseBoundedInt(args, key: "top_items_limit", defaultValue: 15, minValue: 1, maxValue: 100)
                let excludeCloud = try parseOptionalBool(args, key: "exclude_cloud_drives") ?? true
                let maxDepth = try parseOptionalBoundedInt(args, key: "max_depth", minValue: 1, maxValue: 64)
                let maxAge = try parseOptionalBoundedDouble(args, key: "max_age_seconds", minValue: 0, maxValue: 31_536_000) ?? defaultMaxSnapshotAgeSeconds
                let loaded = try await getOrScan(
                    path: rawPath,
                    excludeCloudDrives: excludeCloud,
                    maxDepth: maxDepth,
                    forceRescan: force,
                    maxAgeSeconds: maxAge
                )
                result = MCPResponseBuilder.toolJSONResult(
                    scanSummaryJSON(loaded.result, topItemsLimit: limit, fromSnapshot: loaded.fromSnapshot, capturedAt: loaded.capturedAt)
                )

            case "list_largest_items":
                let rawPath = try parseOptionalString(args, key: "path") ?? "~"
                let force = try parseOptionalBool(args, key: "force_rescan") ?? false
                let excludeCloud = try parseOptionalBool(args, key: "exclude_cloud_drives") ?? true
                let maxAge = try parseOptionalBoundedDouble(args, key: "max_age_seconds", minValue: 0, maxValue: 31_536_000) ?? defaultMaxSnapshotAgeSeconds
                let loaded = try await getOrScan(
                    path: rawPath,
                    excludeCloudDrives: excludeCloud,
                    maxDepth: nil,
                    forceRescan: force,
                    maxAgeSeconds: maxAge
                )
                result = MCPResponseBuilder.toolJSONResult(
                    try listLargestItemsJSON(
                        scan: loaded.result,
                        args: args,
                        fromSnapshot: loaded.fromSnapshot,
                        capturedAt: loaded.capturedAt
                    )
                )

            case "find_not_needed_files":
                let rawPath = try parseOptionalString(args, key: "path") ?? "~"
                let force = try parseOptionalBool(args, key: "force_rescan") ?? false
                let excludeCloud = try parseOptionalBool(args, key: "exclude_cloud_drives") ?? true
                let perGroup = try parseBoundedInt(args, key: "items_per_group", defaultValue: 15, minValue: 1, maxValue: 100)
                let filterCat: JunkCategory?
                if let rawCat = try parseOptionalString(args, key: "junk_category") {
                    guard let cat = JunkCategory(rawValue: rawCat) else {
                        throw MCPValidationError.invalidParameter(
                            "junk_category",
                            "Unknown category '\(rawCat)'. Expected one of: \(JunkCategory.allCases.map(\.rawValue).joined(separator: ", "))."
                        )
                    }
                    filterCat = cat
                } else {
                    filterCat = nil
                }
                let maxAge = try parseOptionalBoundedDouble(args, key: "max_age_seconds", minValue: 0, maxValue: 31_536_000) ?? defaultMaxSnapshotAgeSeconds
                let loaded = try await getOrScan(
                    path: rawPath,
                    excludeCloudDrives: excludeCloud,
                    maxDepth: nil,
                    forceRescan: force,
                    maxAgeSeconds: maxAge
                )
                result = MCPResponseBuilder.toolJSONResult(
                    notNeededJSON(
                        scan: loaded.result,
                        filterCategory: filterCat,
                        itemsPerGroup: perGroup,
                        fromSnapshot: loaded.fromSnapshot,
                        capturedAt: loaded.capturedAt
                    )
                )

            case "get_space_breakdown":
                let rawPath = try parseOptionalString(args, key: "path") ?? "~"
                let force = try parseOptionalBool(args, key: "force_rescan") ?? false
                let excludeCloud = try parseOptionalBool(args, key: "exclude_cloud_drives") ?? true
                let extLimit = try parseBoundedInt(args, key: "extensions_limit", defaultValue: 20, minValue: 1, maxValue: 100)
                let maxAge = try parseOptionalBoundedDouble(args, key: "max_age_seconds", minValue: 0, maxValue: 31_536_000) ?? defaultMaxSnapshotAgeSeconds
                let loaded = try await getOrScan(
                    path: rawPath,
                    excludeCloudDrives: excludeCloud,
                    maxDepth: nil,
                    forceRescan: force,
                    maxAgeSeconds: maxAge
                )
                result = MCPResponseBuilder.toolJSONResult(
                    breakdownJSON(
                        scan: loaded.result,
                        extensionsLimit: extLimit,
                        fromSnapshot: loaded.fromSnapshot,
                        capturedAt: loaded.capturedAt
                    )
                )

            case "list_snapshots":
                result = MCPResponseBuilder.toolJSONResult(snapshotsListJSON())

            case "find_duplicate_files":
                let rawPath = try parseOptionalString(args, key: "path") ?? "~"
                let force = try parseOptionalBool(args, key: "force_rescan") ?? false
                let excludeCloud = try parseOptionalBool(args, key: "exclude_cloud_drives") ?? true
                let minKB = try parseBoundedInt(args, key: "min_size_kb", defaultValue: 100, minValue: 1, maxValue: 1_000_000_000)
                let (minBytes, overflow) = Int64(minKB).multipliedReportingOverflow(by: 1_000)
                if overflow {
                    throw MCPValidationError.invalidParameter("min_size_kb", "Value overflows byte range.")
                }
                let skipPackages = try parseOptionalBool(args, key: "skip_inside_packages") ?? true
                let limit = try parseBoundedInt(args, key: "limit", defaultValue: 25, minValue: 1, maxValue: 200)
                let maxAge = try parseOptionalBoundedDouble(args, key: "max_age_seconds", minValue: 0, maxValue: 31_536_000) ?? defaultMaxSnapshotAgeSeconds
                let loaded = try await getOrScan(
                    path: rawPath,
                    excludeCloudDrives: excludeCloud,
                    maxDepth: nil,
                    forceRescan: force,
                    maxAgeSeconds: maxAge
                )
                let options = DuplicateScanOptions(
                    minFileSizeBytes: minBytes,
                    skipInsidePackages: skipPackages,
                    maxGroups: limit
                )
                let report = try await duplicateDetector.findDuplicates(in: loaded.result.rootNode, options: options)
                result = MCPResponseBuilder.toolJSONResult(
                    duplicateReportJSON(
                        rootPath: loaded.result.rootNode.url.path,
                        report: report,
                        fromSnapshot: loaded.fromSnapshot,
                        capturedAt: loaded.capturedAt
                    )
                )

            default:
                return .failure(id: id, code: -32602, message: "Unknown tool: \(name)")
            }
            return .success(id: id, result: result)
        } catch {
            return .success(id: id, result: MCPResponseBuilder.toolErrorResult("Error: \(error.localizedDescription)"))
        }
    }

    // MARK: - Helpers

    private func resolveURL(_ rawPath: String) -> URL {
        let expanded = (rawPath as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL
    }

    private func parseBoundedInt(
        _ args: JSONValue,
        key: String,
        defaultValue: Int,
        minValue: Int,
        maxValue: Int
    ) throws -> Int {
        guard let raw = args[key], raw != .null else {
            return defaultValue
        }
        guard let parsed = raw.intValue else {
            throw MCPValidationError.invalidParameter(key, "Expected an integer in range \(minValue)...\(maxValue).")
        }
        guard parsed >= minValue && parsed <= maxValue else {
            throw MCPValidationError.invalidParameter(key, "Expected value in range \(minValue)...\(maxValue), got \(parsed).")
        }
        return parsed
    }

    private func parseOptionalBoundedInt(
        _ args: JSONValue,
        key: String,
        minValue: Int,
        maxValue: Int
    ) throws -> Int? {
        guard let raw = args[key], raw != .null else {
            return nil
        }
        guard let parsed = raw.intValue else {
            throw MCPValidationError.invalidParameter(key, "Expected an integer in range \(minValue)...\(maxValue).")
        }
        guard parsed >= minValue && parsed <= maxValue else {
            throw MCPValidationError.invalidParameter(key, "Expected value in range \(minValue)...\(maxValue), got \(parsed).")
        }
        return parsed
    }

    private func parseOptionalBoundedDouble(
        _ args: JSONValue,
        key: String,
        minValue: Double,
        maxValue: Double
    ) throws -> Double? {
        guard let raw = args[key], raw != .null else {
            return nil
        }
        guard let parsed = raw.finiteDoubleValue else {
            throw MCPValidationError.invalidParameter(key, "Expected a finite number in range \(minValue)...\(maxValue).")
        }
        guard parsed >= minValue && parsed <= maxValue else {
            throw MCPValidationError.invalidParameter(key, "Expected value in range \(minValue)...\(maxValue).")
        }
        return parsed
    }

    private func parseOptionalString(_ args: JSONValue, key: String) throws -> String? {
        guard let raw = args[key], raw != .null else { return nil }
        guard let value = raw.stringValue else {
            throw MCPValidationError.invalidParameter(key, "Expected a string.")
        }
        return value
    }

    private func parseOptionalBool(_ args: JSONValue, key: String) throws -> Bool? {
        guard let raw = args[key], raw != .null else { return nil }
        guard let value = raw.boolValue else {
            throw MCPValidationError.invalidParameter(key, "Expected a boolean.")
        }
        return value
    }

    private func parseOptionalStringArray(_ args: JSONValue, key: String) throws -> [String]? {
        guard let raw = args[key], raw != .null else { return nil }
        guard let arr = raw.arrayValue else {
            throw MCPValidationError.invalidParameter(key, "Expected an array of strings.")
        }
        var strings: [String] = []
        strings.reserveCapacity(arr.count)
        for item in arr {
            guard let s = item.stringValue else {
                throw MCPValidationError.invalidParameter(key, "All elements must be strings.")
            }
            strings.append(s)
        }
        return strings
    }

    private func cacheResult(key: String, result: ScanResult, capturedAt: Date) {
        scanCache[key] = (result, capturedAt)
        scanCacheOrder.removeAll { $0 == key }
        scanCacheOrder.append(key)
        while scanCacheOrder.count > maxCacheEntries {
            let evicted = scanCacheOrder.removeFirst()
            scanCache.removeValue(forKey: evicted)
        }
    }

    private func getOrScan(
        path: String,
        excludeCloudDrives: Bool,
        maxDepth: Int?,
        forceRescan: Bool,
        maxAgeSeconds: TimeInterval
    ) async throws -> (result: ScanResult, fromSnapshot: Bool, capturedAt: Date) {
        let url = resolveURL(path)
        let depthKey = maxDepth.map(String.init) ?? "full"
        let cacheKey = "\(url.path)|cloud=\(excludeCloudDrives)|depth=\(depthKey)"
        let now = Date()

        func isFresh(_ date: Date) -> Bool {
            let age = now.timeIntervalSince(date)
            return age >= 0 && age <= maxAgeSeconds
        }

        if !forceRescan && maxAgeSeconds > 0 {
            let cached = scanCache[cacheKey]

            // Check on-disk stores (MCP store + optional read-only app store) for the newest matching snapshot.
            let candidateMeta: (store: ScanSnapshotStore, meta: SnapshotMetadata)? = {
                var best: (ScanSnapshotStore, SnapshotMetadata)?
                var stores = [snapshotStore]
                if let appSnapshotStore {
                    stores.append(appSnapshotStore)
                }
                for store in stores {
                    if let meta = store.listMetadata().first(where: {
                        $0.rootPath == url.path
                            && $0.maxDepth == maxDepth
                            && $0.excludedCloudDrives == excludeCloudDrives
                    }) {
                        if let currentBest = best {
                            if meta.capturedAt > currentBest.1.capturedAt {
                                best = (store, meta)
                            }
                        } else {
                            best = (store, meta)
                        }
                    }
                }
                return best
            }()

            if let cached, isFresh(cached.capturedAt) {
                if let disk = candidateMeta,
                   isFresh(disk.meta.capturedAt),
                   disk.meta.capturedAt > cached.capturedAt,
                   let stored = try? disk.store.load(metadata: disk.meta)
                {
                    cacheResult(key: cacheKey, result: stored.scanResult, capturedAt: stored.metadata.capturedAt)
                    return (stored.scanResult, true, stored.metadata.capturedAt)
                }
                return (cached.result, true, cached.capturedAt)
            }

            if let disk = candidateMeta,
               isFresh(disk.meta.capturedAt),
               let stored = try? disk.store.load(metadata: disk.meta)
            {
                cacheResult(key: cacheKey, result: stored.scanResult, capturedAt: stored.metadata.capturedAt)
                return (stored.scanResult, true, stored.metadata.capturedAt)
            }
        }

        let options = ScanOptions(excludeCloudDrives: excludeCloudDrives, maxDepth: maxDepth)
        let result = try await scanner.scan(rootURL: url, options: options)
        let capturedAt = Date()
        cacheResult(key: cacheKey, result: result, capturedAt: capturedAt)
        // Only write to MCP's own isolated snapshotStore — never mutate ClearSpaceApp's snapshot store.
        _ = try? snapshotStore.save(scanResult: result, capturedAt: capturedAt)
        return (result, false, capturedAt)
    }

    private func snapshotsListJSON() -> JSONValue {
        let formatter = ISO8601DateFormatter()
        var merged = snapshotStore.listMetadata().map { ($0, "mcp") }
        if let appSnapshotStore {
            merged.append(contentsOf: appSnapshotStore.listMetadata().map { ($0, "app") })
        }
        merged.sort { $0.0.capturedAt > $1.0.capturedAt }

        let items = merged.map { pair -> JSONValue in
            let meta = pair.0
            return .object([
                "source": .string(pair.1),
                "root_path": .string(meta.rootPath),
                "root_name": .string(meta.rootName),
                "captured_at": .string(formatter.string(from: meta.capturedAt)),
                "max_depth": meta.maxDepth.map { .int(Int64($0)) } ?? .null,
                "exclude_cloud_drives": .bool(meta.excludedCloudDrives),
                "total_allocated_bytes": .int(meta.totalAllocatedBytes),
                "total_formatted": .string(ByteFormatting.string(from: meta.totalAllocatedBytes)),
                "total_files_scanned": .int(Int64(meta.totalFilesScanned)),
                "reclaimable_bytes": .int(meta.reclaimableBytes),
                "reclaimable_formatted": .string(ByteFormatting.string(from: meta.reclaimableBytes)),
            ])
        }
        return .object([
            "snapshot_directory": .string(snapshotStore.directoryURL.path),
            "sharing_app_snapshots": .bool(sharesAppSnapshots),
            "count": .int(Int64(items.count)),
            "snapshots": .array(items),
        ])
    }

    private func volumeStatusJSON(path: String) throws -> JSONValue {
        let url = resolveURL(path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MCPValidationError.invalidParameter("path", "Path does not exist: \(url.path)")
        }
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]
        let values = try url.resourceValues(forKeys: keys)
        let name = values.volumeName ?? "Macintosh HD"
        let total = Int64(values.volumeTotalCapacity ?? 0)
        let available: Int64
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            available = important
        } else {
            available = Int64(values.volumeAvailableCapacity ?? 0)
        }
        let info = VolumeInfo(name: name, rootURL: url, totalBytes: total, availableBytes: available)
        return .object([
            "volume_name": .string(info.name),
            "root_path": .string(info.rootURL.path),
            "total_bytes": .int(info.totalBytes),
            "total_formatted": .string(ByteFormatting.string(from: info.totalBytes)),
            "used_bytes": .int(info.usedBytes),
            "used_formatted": .string(ByteFormatting.string(from: info.usedBytes)),
            "available_bytes": .int(info.availableBytes),
            "available_formatted": .string(ByteFormatting.string(from: info.availableBytes)),
            "used_percent": .double((info.usedFraction * 1000).rounded() / 10.0),
            "safety_mode": .string(safetyGuard.mode.rawValue),
            "read_only": .bool(true),
        ])
    }

    private func safetyStatusJSON(checkPath: String?) -> JSONValue {
        let hooks: [JSONValue] = safetyGuard.activeHooks.map { hook in
            .object([
                "name": .string(hook.name),
                "summary": .string(hook.summary),
            ])
        }
        let formatter = ISO8601DateFormatter()
        let rawEntries = safetyGuard.auditLog
        let auditEntries: [JSONValue] = rawEntries.map { entry in
            .object([
                "timestamp": .string(formatter.string(from: entry.timestamp)),
                "outcome": .string(entry.outcome.rawValue),
                "target": .string(entry.targetSummary),
                "reason": .string(entry.reason),
            ])
        }
        var dict: [String: JSONValue] = [
            "mode": .string(safetyGuard.mode.rawValue),
            "deletion_enabled": .bool(safetyGuard.isDeletionEnabled),
            "read_only": .bool(true),
            "active_hooks": .array(hooks),
            "audit_log_count": .int(Int64(auditEntries.count)),
            "audit_log": .array(auditEntries),
        ]
        if let checkPath, !checkPath.isEmpty {
            let url = resolveURL(checkPath)
            dict["checked_path"] = .string(url.path)
            dict["is_protected_path"] = .bool(safetyGuard.isProtectedPath(url))
        }
        return .object(dict)
    }

    private func nodeJSON(_ node: DiskNode) -> JSONValue {
        var obj: [String: JSONValue] = [
            "name": .string(node.name),
            "path": .string(node.url.path),
            "is_directory": .bool(node.isDirectory),
            "is_package": .bool(node.isPackage),
            "allocated_bytes": .int(node.allocatedSize),
            "logical_bytes": .int(node.logicalSize),
            "size_formatted": .string(node.formattedSize),
            "file_count": .int(Int64(node.fileCount)),
            "category": .string(node.category.rawValue),
            "extension": .string(node.fileExtension),
            "reclaimable_bytes": .int(node.reclaimableSize),
            "is_protected_path": .bool(safetyGuard.isProtectedPath(node.url)),
        ]
        if let modified = node.modificationDate {
            obj["modified_iso8601"] = .string(ISO8601DateFormatter().string(from: modified))
        }
        if let junk = node.junkClassification {
            obj["junk_category"] = .string(junk.category.rawValue)
            obj["junk_safety"] = .string(junk.safety.rawValue)
            obj["junk_reason"] = .string(junk.reason)
        }
        return .object(obj)
    }

    private func snapshotFreshnessFields(fromSnapshot: Bool, capturedAt: Date) -> [String: JSONValue] {
        let formatter = ISO8601DateFormatter()
        let age = max(0, Int64(Date().timeIntervalSince(capturedAt)))
        return [
            "from_snapshot": .bool(fromSnapshot),
            "snapshot_captured_at": .string(formatter.string(from: capturedAt)),
            "snapshot_age_seconds": .int(age),
        ]
    }

    private func scanSummaryJSON(_ scan: ScanResult, topItemsLimit: Int, fromSnapshot: Bool, capturedAt: Date) -> JSONValue {
        let root = scan.rootNode
        let categories = NodeFilterEngine.categoryBreakdown(for: root)
        let junk = NodeFilterEngine.junkBreakdown(for: root, maxItemsPerGroup: 1)
        let topItems = Array(root.children.prefix(topItemsLimit)).map(nodeJSON)
        let freshness = snapshotFreshnessFields(fromSnapshot: fromSnapshot, capturedAt: capturedAt)

        return .object([
            "read_only": .bool(true),
            "from_snapshot": freshness["from_snapshot"] ?? .bool(fromSnapshot),
            "snapshot_captured_at": freshness["snapshot_captured_at"] ?? .null,
            "snapshot_age_seconds": freshness["snapshot_age_seconds"] ?? .int(0),
            "root_path": .string(root.url.path),
            "total_allocated_bytes": .int(root.allocatedSize),
            "total_formatted": .string(root.formattedSize),
            "total_files_scanned": .int(Int64(scan.totalFilesScanned)),
            "total_directories_scanned": .int(Int64(scan.totalDirectoriesScanned)),
            "skipped_permission_count": .int(Int64(scan.skippedPermissionCount)),
            "exclude_cloud_drives": .bool(scan.excludedCloudDrives),
            "excluded_cloud_drive_count": .int(Int64(scan.excludedCloudDriveCount)),
            "excluded_cloud_drive_paths": .array(scan.excludedCloudDrivePaths.map { .string($0.path) }),
            "max_depth": scan.maxDepth.map { .int(Int64($0)) } ?? .null,
            "duration_seconds": .double((scan.durationSeconds * 1000).rounded() / 1000.0),
            "reclaimable_bytes": .int(junk.totalReclaimableBytes),
            "reclaimable_formatted": .string(ByteFormatting.string(from: junk.totalReclaimableBytes)),
            "reclaimable_item_count": .int(Int64(junk.totalItemCount)),
            "categories": .array(categories.map { stat in
                .object([
                    "category": .string(stat.category.rawValue),
                    "display_name": .string(stat.category.displayName),
                    "bytes": .int(stat.totalBytes),
                    "formatted": .string(ByteFormatting.string(from: stat.totalBytes)),
                    "file_count": .int(Int64(stat.fileCount)),
                    "percent": .double((stat.percentage * 10).rounded() / 10.0),
                ])
            }),
            "top_items": .array(topItems),
        ])
    }

    private func listLargestItemsJSON(
        scan: ScanResult,
        args: JSONValue,
        fromSnapshot: Bool,
        capturedAt: Date
    ) throws -> JSONValue {
        var criteria = FilterCriteria()
        if let rawScope = try parseOptionalString(args, key: "scope") {
            switch rawScope {
            case "current_folder":
                criteria.scope = .currentFolder
            case "all_matching_files":
                criteria.scope = .allMatchingFiles
            default:
                throw MCPValidationError.invalidParameter("scope", "Expected 'current_folder' or 'all_matching_files', got '\(rawScope)'.")
            }
        } else {
            criteria.scope = .allMatchingFiles
        }
        if let query = try parseOptionalString(args, key: "search") {
            criteria.searchQuery = query
        }
        if let catRaw = try parseOptionalString(args, key: "category") {
            guard let cat = FileCategory(rawValue: catRaw) else {
                throw MCPValidationError.invalidParameter(
                    "category",
                    "Unknown category '\(catRaw)'. Expected one of: \(FileCategory.allCases.map(\.rawValue).joined(separator: ", "))."
                )
            }
            criteria.selectedCategories = [cat]
        }
        let minMB = try parseOptionalBoundedDouble(args, key: "min_size_mb", minValue: 0, maxValue: 1_000_000_000)
        let maxMB = try parseOptionalBoundedDouble(args, key: "max_size_mb", minValue: 0, maxValue: 1_000_000_000)
        if let maxMB, maxMB <= 0 {
            throw MCPValidationError.invalidParameter("max_size_mb", "Expected a positive number greater than 0.")
        }
        if let minMB, let maxMB, minMB > maxMB {
            throw MCPValidationError.invalidParameter("min_size_mb", "min_size_mb (\(minMB)) must not exceed max_size_mb (\(maxMB)).")
        }
        if let minMB, minMB > 0 {
            criteria.sizePreset = .custom
            criteria.customMinMB = minMB
        }
        if let maxMB {
            criteria.sizePreset = .custom
            criteria.customMaxMB = maxMB
        }
        if let exts = try parseOptionalStringArray(args, key: "extensions") {
            criteria.selectedExtensions = Set(exts)
        }
        if try parseOptionalBool(args, key: "only_not_needed") == true {
            criteria.onlyNotNeeded = true
        }
        if let junkRaw = try parseOptionalString(args, key: "junk_category") {
            guard let junkCat = JunkCategory(rawValue: junkRaw) else {
                throw MCPValidationError.invalidParameter(
                    "junk_category",
                    "Unknown category '\(junkRaw)'. Expected one of: \(JunkCategory.allCases.map(\.rawValue).joined(separator: ", "))."
                )
            }
            criteria.selectedJunkCategories = [junkCat]
            criteria.onlyNotNeeded = true
        }

        let limit = try parseBoundedInt(args, key: "limit", defaultValue: 25, minValue: 1, maxValue: 200)
        let result = NodeFilterEngine.filteredItems(
            root: scan.rootNode,
            currentFolder: scan.rootNode,
            criteria: criteria,
            flatLimit: limit
        )
        let limitedItems = Array(result.items.prefix(limit))
        let isTruncated = result.isTruncated || result.items.count > limit
        let freshness = snapshotFreshnessFields(fromSnapshot: fromSnapshot, capturedAt: capturedAt)

        return .object([
            "read_only": .bool(true),
            "from_snapshot": freshness["from_snapshot"] ?? .bool(fromSnapshot),
            "snapshot_captured_at": freshness["snapshot_captured_at"] ?? .null,
            "snapshot_age_seconds": freshness["snapshot_age_seconds"] ?? .int(0),
            "root_path": .string(scan.rootNode.url.path),
            "total_matched_count": .int(Int64(result.totalMatchedCount)),
            "total_matched_bytes": .int(result.totalMatchedBytes),
            "total_matched_formatted": .string(ByteFormatting.string(from: result.totalMatchedBytes)),
            "truncated": .bool(isTruncated),
            "items": .array(limitedItems.map(nodeJSON)),
        ])
    }

    private func notNeededJSON(
        scan: ScanResult,
        filterCategory: JunkCategory?,
        itemsPerGroup: Int,
        fromSnapshot: Bool,
        capturedAt: Date
    ) -> JSONValue {
        let summary = NodeFilterEngine.junkBreakdown(for: scan.rootNode, maxItemsPerGroup: itemsPerGroup)
        let groups = summary.groups.filter { filterCategory == nil || $0.category == filterCategory }
        let totalBytes = groups.reduce(Int64(0)) { $0 + $1.totalBytes }
        let totalCount = groups.reduce(0) { $0 + $1.itemCount }
        let freshness = snapshotFreshnessFields(fromSnapshot: fromSnapshot, capturedAt: capturedAt)

        return .object([
            "read_only": .bool(true),
            "from_snapshot": freshness["from_snapshot"] ?? .bool(fromSnapshot),
            "snapshot_captured_at": freshness["snapshot_captured_at"] ?? .null,
            "snapshot_age_seconds": freshness["snapshot_age_seconds"] ?? .int(0),
            "root_path": .string(scan.rootNode.url.path),
            "total_reclaimable_bytes": .int(totalBytes),
            "total_reclaimable_formatted": .string(ByteFormatting.string(from: totalBytes)),
            "total_item_count": .int(Int64(totalCount)),
            "note": .string("Read-only preview. Nothing has been deleted."),
            "groups": .array(groups.map { group in
                .object([
                    "category": .string(group.category.rawValue),
                    "display_name": .string(group.category.displayName),
                    "total_bytes": .int(group.totalBytes),
                    "total_formatted": .string(ByteFormatting.string(from: group.totalBytes)),
                    "item_count": .int(Int64(group.itemCount)),
                    "items": .array(group.items.map(nodeJSON)),
                ])
            }),
        ])
    }

    private func breakdownJSON(
        scan: ScanResult,
        extensionsLimit: Int,
        fromSnapshot: Bool,
        capturedAt: Date
    ) -> JSONValue {
        let categories = NodeFilterEngine.categoryBreakdown(for: scan.rootNode)
        let extensions = NodeFilterEngine.extensionBreakdown(for: scan.rootNode, limit: extensionsLimit)
        let freshness = snapshotFreshnessFields(fromSnapshot: fromSnapshot, capturedAt: capturedAt)

        return .object([
            "read_only": .bool(true),
            "from_snapshot": freshness["from_snapshot"] ?? .bool(fromSnapshot),
            "snapshot_captured_at": freshness["snapshot_captured_at"] ?? .null,
            "snapshot_age_seconds": freshness["snapshot_age_seconds"] ?? .int(0),
            "root_path": .string(scan.rootNode.url.path),
            "total_bytes": .int(scan.rootNode.allocatedSize),
            "total_formatted": .string(scan.rootNode.formattedSize),
            "categories": .array(categories.map { stat in
                .object([
                    "category": .string(stat.category.rawValue),
                    "display_name": .string(stat.category.displayName),
                    "bytes": .int(stat.totalBytes),
                    "formatted": .string(ByteFormatting.string(from: stat.totalBytes)),
                    "file_count": .int(Int64(stat.fileCount)),
                    "percent": .double((stat.percentage * 10).rounded() / 10.0),
                ])
            }),
            "top_extensions": .array(extensions.map { stat in
                .object([
                    "extension": .string(stat.fileExtension),
                    "label": .string(stat.displayLabel),
                    "bytes": .int(stat.totalBytes),
                    "formatted": .string(ByteFormatting.string(from: stat.totalBytes)),
                    "file_count": .int(Int64(stat.fileCount)),
                    "percent": .double((stat.percentage * 10).rounded() / 10.0),
                ])
            }),
        ])
    }

    private func duplicateReportJSON(
        rootPath: String,
        report: DuplicateReport,
        fromSnapshot: Bool,
        capturedAt: Date
    ) -> JSONValue {
        let freshness = snapshotFreshnessFields(fromSnapshot: fromSnapshot, capturedAt: capturedAt)
        return .object([
            "read_only": .bool(true),
            "from_snapshot": freshness["from_snapshot"] ?? .bool(fromSnapshot),
            "snapshot_captured_at": freshness["snapshot_captured_at"] ?? .null,
            "snapshot_age_seconds": freshness["snapshot_age_seconds"] ?? .int(0),
            "root_path": .string(rootPath),
            "total_wasted_bytes": .int(report.totalWastedBytes),
            "total_wasted_formatted": .string(ByteFormatting.string(from: report.totalWastedBytes)),
            "total_duplicate_groups": .int(Int64(report.groups.count)),
            "total_extra_copies": .int(Int64(report.totalDuplicateFiles)),
            "skipped_hardlink_count": .int(Int64(report.skippedHardlinkCount)),
            "min_file_size_bytes": .int(report.minFileSizeBytes),
            "duration_seconds": .double((report.durationSeconds * 1000).rounded() / 1000.0),
            "note": .string("Read-only SHA-256 verification (excludes Trash). Nothing has been deleted."),
            "groups": .array(report.groups.map { group in
                .object([
                    "sha256": .string(group.sha256),
                    "file_count": .int(Int64(group.fileCount)),
                    "logical_bytes": .int(group.logicalSize),
                    "allocated_bytes": .int(group.allocatedSize),
                    "wasted_bytes": .int(group.wastedBytes),
                    "wasted_formatted": .string(ByteFormatting.string(from: group.wastedBytes)),
                    "files": .array(group.files.map { file in
                        .object([
                            "name": .string(file.name),
                            "path": .string(file.url.path),
                        ])
                    }),
                ])
            }),
        ])
    }
}

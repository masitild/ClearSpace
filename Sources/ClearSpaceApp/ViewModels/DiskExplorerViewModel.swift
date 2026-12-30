import AppKit
import ClearSpaceCore
import Foundation
import Observation

enum WorkspaceViewMode: String, CaseIterable, Identifiable {
    case treemap
    case breakdown
    case fileList
    case notNeeded
    case duplicates

    var id: String { rawValue }

    var title: String {
        switch self {
        case .treemap: return "Treemap"
        case .breakdown: return "Breakdown"
        case .fileList: return "Files"
        case .notNeeded: return "Not Needed"
        case .duplicates: return "Duplicates"
        }
    }

    var sfSymbol: String {
        switch self {
        case .treemap: return "square.grid.2x2.fill"
        case .breakdown: return "chart.pie.fill"
        case .fileList: return "list.bullet.indent"
        case .notNeeded: return "sparkles"
        case .duplicates: return "doc.on.doc.fill"
        }
    }
}

enum ActiveSheet: Identifiable {
    case safety
    case access
    case trash(PendingTrashBatch)

    var id: String {
        switch self {
        case .safety: return "safety"
        case .access: return "access"
        case .trash(let batch): return "trash-\(batch.id.uuidString)"
        }
    }
}

struct QuickLocation: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let sfSymbol: String
    let url: URL
}

@MainActor
@Observable
final class DiskExplorerViewModel {
    // System & safety state
    var volumeInfo: VolumeInfo = VolumeInfo.current()
    let safetyGuard = SafetyGuard(auditLogURL: SafetyGuard.defaultAuditLogURL())
    private let snapshotStore = ScanSnapshotStore()

    // Scan & snapshot state
    private var activeScanResult: ScanResult?
    var rootNode: DiskNode?
    var currentFolder: DiskNode?
    var navigationStack: [DiskNode] = []
    var selection: FileSelectionState = FileSelectionState()
    private var _primarySelectedNode: DiskNode?
    var selectedNode: DiskNode? {
        get {
            guard let primaryID = selection.primaryID else { return _primarySelectedNode }
            if let match = displayedNodes.first(where: { $0.id == primaryID }) {
                return match
            }
            if let cached = _primarySelectedNode, cached.id == primaryID {
                return cached
            }
            return currentFolder?.children.first(where: { $0.id == primaryID })
        }
        set {
            _primarySelectedNode = newValue
            if let newValue {
                selection.selectSingle(newValue)
            } else {
                selection.clear()
            }
        }
    }
    var lastScanURL: URL?

    // Live FSEvents monitoring
    var liveWatchEnabled: Bool = true {
        didSet {
            if liveWatchEnabled != oldValue {
                updateLiveFilesystemWatcher()
            }
        }
    }
    private(set) var isLiveWatching: Bool = false

    var savedSnapshots: [SnapshotMetadata] = []
    var activeSnapshotDate: Date?
    var isRestoredFromSnapshot: Bool = false

    var isScanning: Bool = false
    var isLoadingSnapshot: Bool = false
    var activeScanTargetName: String?
    var scanProgress: ScanProgress = ScanProgress()
    var scanError: String?
    var inaccessiblePaths: [URL] = []
    var skippedPermissionCount: Int = 0
    var excludedCloudDriveCount: Int = 0
    var excludedCloudDrivePaths: [URL] = []
    var activeScanMaxDepth: Int? = nil
    var lastScanDuration: TimeInterval = 0

    // Scan options
    var excludeCloudDrives: Bool = true
    var quickScanDepth: Int = 3

    // UI state
    var activeViewMode: WorkspaceViewMode = .treemap
    var isInspectorVisible: Bool = true
    var activeSheet: ActiveSheet?
    var isSafetySheetPresented: Bool {
        get {
            if case .safety = activeSheet { return true }
            return false
        }
        set {
            if newValue {
                activeSheet = .safety
            } else if case .safety = activeSheet {
                activeSheet = nil
            }
        }
    }
    var isAccessSheetPresented: Bool {
        get {
            if case .access = activeSheet { return true }
            return false
        }
        set {
            if newValue {
                activeSheet = .access
            } else if case .access = activeSheet {
                activeSheet = nil
            }
        }
    }
    var accessItems: [FolderAccessItem] = []
    var isHotspotsScan: Bool = false
    var isCleanupModeUnlocked: Bool = false
    var pendingTrashBatch: PendingTrashBatch? {
        get {
            if case .trash(let batch) = activeSheet { return batch }
            return nil
        }
        set {
            if let batch = newValue {
                activeSheet = .trash(batch)
            } else if case .trash = activeSheet {
                activeSheet = nil
            }
        }
    }
    var isPreparingTrash: Bool = false
    var isExecutingTrash: Bool = false
    var statusToast: String?

    // Duplicate detection state
    var duplicateReport: DuplicateReport?
    var isScanningDuplicates: Bool = false
    var duplicateProgress: DuplicateScanProgress = DuplicateScanProgress()
    var duplicateMinSizeBytes: Int64 = 100_000
    var skipInsidePackages: Bool = true
    var duplicateError: String?

    // Filters
    var criteria: FilterCriteria = FilterCriteria() {
        didSet {
            if criteria != oldValue {
                let isSearchChange = criteria.searchQuery != oldValue.searchQuery
                scheduleRecomputeFilteredItems(debounced: isSearchChange)
            }
        }
    }

    // Cached computed results
    private(set) var filterResult: FilterResult = FilterResult(
        items: [],
        totalMatchedCount: 0,
        totalMatchedBytes: 0,
        isTruncated: false
    )
    private(set) var categoryStats: [CategoryStat] = []
    private(set) var extensionStats: [ExtensionStat] = []
    private(set) var junkSummary: JunkSummary = .empty

    let quickLocations: [QuickLocation]

    private let scanner = DiskScanner()
    private let duplicateDetector = DuplicateDetector()
    private let fsWatcher = DiskFSEventsWatcher()
    private var scanTask: Task<Void, Never>?
    private var duplicateTask: Task<Void, Never>?
    private var snapshotLoadTask: Task<Void, Never>?
    private var trashPreflightTask: Task<Void, Never>?
    private var filterTask: Task<Void, Never>?
    private var fsEventsDebounceTask: Task<Void, Never>?
    private var fsEventsRefreshTask: Task<Void, Never>?
    private var pendingFSEventPaths = Set<String>()
    private var recentlyPrunedPaths: [String: Date] = [:]
    private var scanGeneration: UInt64 = 0
    private var duplicateGeneration: UInt64 = 0
    private var trashPreflightGeneration: UInt64 = 0
    private var filterGeneration: UInt64 = 0

    init() {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        self.quickLocations = [
            QuickLocation(
                id: "home",
                title: "Home Folder",
                subtitle: "Recommended overview",
                sfSymbol: "house.fill",
                url: home
            ),
            QuickLocation(
                id: "downloads",
                title: "Downloads",
                subtitle: "Installers, archives, media",
                sfSymbol: "arrow.down.circle.fill",
                url: home.appendingPathComponent("Downloads")
            ),
            QuickLocation(
                id: "library",
                title: "Library & Caches",
                subtitle: "App caches, logs, dev builds",
                sfSymbol: "books.vertical.fill",
                url: home.appendingPathComponent("Library")
            ),
            QuickLocation(
                id: "documents",
                title: "Documents",
                subtitle: "Projects and files",
                sfSymbol: "doc.fill",
                url: home.appendingPathComponent("Documents")
            ),
            QuickLocation(
                id: "desktop",
                title: "Desktop",
                subtitle: "Desktop clutter",
                sfSymbol: "menubar.dock.rectangle",
                url: home.appendingPathComponent("Desktop")
            ),
            QuickLocation(
                id: "applications",
                title: "Applications",
                subtitle: "Installed Mac apps",
                sfSymbol: "app.badge.fill",
                url: URL(fileURLWithPath: "/Applications")
            ),
            QuickLocation(
                id: "root",
                title: "Macintosh HD",
                subtitle: "Full disk (slower)",
                sfSymbol: "internaldrive.fill",
                url: URL(fileURLWithPath: "/")
            ),
        ]

        // Load saved snapshot metadata (never dropped on cancel) and the most recent snapshot off the main thread.
        let storeRef = self.snapshotStore
        self.isLoadingSnapshot = true
        self.snapshotLoadTask = Task { [weak self] in
            let list = await Task.detached(priority: .userInitiated) {
                storeRef.listMetadata()
            }.value
            await MainActor.run {
                self?.savedSnapshots = list
            }
            guard !Task.isCancelled else {
                await MainActor.run { self?.isLoadingSnapshot = false }
                return
            }
            let recent = await Task.detached(priority: .userInitiated) {
                try? storeRef.loadMostRecent()
            }.value
            guard !Task.isCancelled else {
                await MainActor.run { self?.isLoadingSnapshot = false }
                return
            }
            await MainActor.run {
                guard let self else { return }
                self.isLoadingSnapshot = false
                if self.rootNode == nil && !self.isScanning, let recent {
                    self.applyScanResult(
                        recent.scanResult,
                        capturedAt: recent.metadata.capturedAt,
                        fromSnapshot: true
                    )
                    self.lastScanURL = URL(fileURLWithPath: recent.metadata.rootPath)
                }
            }
        }
    }

    var canNavigateUp: Bool {
        navigationStack.count > 1
    }

    var displayedNodes: [DiskNode] {
        filterResult.items
    }

    var currentFolderBytes: Int64 {
        currentFolder?.allocatedSize ?? 0
    }

    func refreshVolumeInfo() {
        volumeInfo = VolumeInfo.current(for: lastScanURL ?? URL(fileURLWithPath: "/"))
    }

    func snapshotMetadata(for url: URL) -> SnapshotMetadata? {
        let normalized = url.standardizedFileURL.path
        return savedSnapshots.first(where: { $0.rootPath == normalized })
    }

    /// Opens a location asynchronously from a saved snapshot if available; otherwise starts a fresh scan.
    func openLocation(url: URL) {
        let standardized = url.standardizedFileURL
        snapshotLoadTask?.cancel()
        isLoadingSnapshot = true
        let storeRef = self.snapshotStore

        snapshotLoadTask = Task { [weak self] in
            let stored = await Task.detached(priority: .userInitiated) {
                try? storeRef.loadLatest(for: standardized)
            }.value
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.isLoadingSnapshot = false
                if let stored {
                    self.cancelScan()
                    self.scanError = nil
                    self.lastScanURL = standardized
                    self.applyScanResult(
                        stored.scanResult,
                        capturedAt: stored.metadata.capturedAt,
                        fromSnapshot: true
                    )
                } else {
                    self.startScan(url: standardized)
                }
            }
        }
    }

    /// Opens a specific saved snapshot entry asynchronously off the main thread.
    func openSnapshot(_ metadata: SnapshotMetadata) {
        snapshotLoadTask?.cancel()
        isLoadingSnapshot = true
        let storeRef = self.snapshotStore

        snapshotLoadTask = Task { [weak self] in
            let stored = await Task.detached(priority: .userInitiated) {
                try? storeRef.load(metadata: metadata)
            }.value
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.isLoadingSnapshot = false
                if let stored {
                    self.cancelScan()
                    self.scanError = nil
                    self.lastScanURL = URL(fileURLWithPath: stored.metadata.rootPath)
                    self.applyScanResult(
                        stored.scanResult,
                        capturedAt: stored.metadata.capturedAt,
                        fromSnapshot: true
                    )
                } else {
                    self.showToast("Snapshot file missing — starting fresh scan")
                    self.startScan(
                        url: URL(fileURLWithPath: metadata.rootPath),
                        maxDepth: metadata.maxDepth
                    )
                }
            }
        }
    }

    var isAnyScanRunning: Bool {
        isScanning || isScanningDuplicates
    }

    func refreshAccessStatus() {
        Task { [weak self] in
            let items = await Task.detached(priority: .userInitiated) {
                AccessPrecheck.inspectStandardLocations()
            }.value
            self?.accessItems = items
        }
    }

    func openFullDiskAccessSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    func startHotspotsScan() {
        cancelScan()
        snapshotLoadTask?.cancel()
        isLoadingSnapshot = false
        let generation = scanGeneration
        let homeURL = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL
        scanError = nil
        activeScanTargetName = "Big Unneeded Hotspots"
        scanProgress = ScanProgress(currentPath: "Big Unneeded Hotspots")
        isScanning = true
        refreshVolumeInfo()

        let options = ScanOptions(excludeCloudDrives: excludeCloudDrives, maxDepth: nil)
        let scannerRef = self.scanner
        let reportProgress: @Sendable (ScanProgress) -> Void = { [weak self] progress in
            Task { @MainActor [weak self] in
                guard let self, self.isScanning, self.scanGeneration == generation else { return }
                self.scanProgress = progress
            }
        }
        scanTask = Task { [weak self] in
            let detached = Task.detached(priority: .userInitiated) {
                try await scannerRef.scanHotspots(options: options, onProgress: reportProgress)
            }
            do {
                let result = try await withTaskCancellationHandler {
                    try await detached.value
                } onCancel: {
                    detached.cancel()
                }

                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.scanGeneration == generation else { return }
                    self.lastScanURL = homeURL
                    // Do not overwrite the full Home Folder snapshot with a virtual Hotspots scan.
                    self.applyScanResult(result, capturedAt: Date(), fromSnapshot: false, hotspots: true)
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard let self, self.scanGeneration == generation else { return }
                    self.isScanning = false
                    self.activeScanTargetName = nil
                }
            } catch {
                await MainActor.run {
                    guard let self, self.scanGeneration == generation else { return }
                    self.isScanning = false
                    self.activeScanTargetName = nil
                    self.scanError = error.localizedDescription
                }
            }
        }
    }

    func startScanAll() {
        startScan(url: URL(fileURLWithPath: "/"), maxDepth: nil, runDuplicatesAfter: true)
    }

    func startQuickScan(url: URL? = nil) {
        let target = url ?? lastScanURL ?? URL(fileURLWithPath: NSHomeDirectory())
        startScan(url: target, maxDepth: quickScanDepth, runDuplicatesAfter: false)
    }

    func startQuickScanAll() {
        startScan(url: URL(fileURLWithPath: "/"), maxDepth: quickScanDepth, runDuplicatesAfter: false)
    }

    func stopAllScans() {
        cancelScan()
        cancelDuplicateScan()
    }

    func startScan(url: URL, maxDepth: Int? = nil, runDuplicatesAfter: Bool = false) {
        cancelScan()
        snapshotLoadTask?.cancel()
        isLoadingSnapshot = false
        let generation = scanGeneration
        let standardized = url.standardizedFileURL
        scanError = nil
        activeScanTargetName = standardized.lastPathComponent.isEmpty ? standardized.path : standardized.lastPathComponent
        scanProgress = ScanProgress(currentPath: standardized.path)
        isScanning = true
        refreshVolumeInfo()

        let options = ScanOptions(excludeCloudDrives: excludeCloudDrives, maxDepth: maxDepth)
        let scannerRef = self.scanner
        let storeRef = self.snapshotStore
        let reportProgress: @Sendable (ScanProgress) -> Void = { [weak self] progress in
            Task { @MainActor [weak self] in
                guard let self, self.isScanning, self.scanGeneration == generation else { return }
                self.scanProgress = progress
            }
        }
        scanTask = Task { [weak self] in
            let detached = Task.detached(priority: .userInitiated) {
                try await scannerRef.scan(rootURL: standardized, options: options, onProgress: reportProgress)
            }
            do {
                let result = try await withTaskCancellationHandler {
                    try await detached.value
                } onCancel: {
                    detached.cancel()
                }

                guard !Task.isCancelled else { return }
                let capturedAt = Date()
                await MainActor.run {
                    guard let self, self.scanGeneration == generation else { return }
                    self.lastScanURL = standardized
                    self.applyScanResult(result, capturedAt: capturedAt, fromSnapshot: false, hotspots: false)
                    if runDuplicatesAfter {
                        self.startDuplicateScan()
                    }
                }

                // Persist snapshot off the main thread; ignore errors gracefully (e.g. read-only sandbox).
                let updatedList = await Task.detached(priority: .utility) {
                    _ = try? storeRef.save(scanResult: result, capturedAt: capturedAt)
                    return storeRef.listMetadata()
                }.value
                await MainActor.run {
                    self?.savedSnapshots = updatedList
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard let self, self.scanGeneration == generation else { return }
                    self.isScanning = false
                    self.activeScanTargetName = nil
                }
            } catch {
                await MainActor.run {
                    guard let self, self.scanGeneration == generation else { return }
                    self.isScanning = false
                    self.activeScanTargetName = nil
                    self.scanError = error.localizedDescription
                }
            }
        }
    }

    func cancelScan() {
        stopLiveFilesystemWatcher()
        scanGeneration &+= 1
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
        activeScanTargetName = nil
    }

    func startDuplicateScan() {
        guard let targetRoot = currentFolder ?? rootNode else { return }
        cancelDuplicateScan()
        let generation = duplicateGeneration
        duplicateError = nil
        duplicateProgress = DuplicateScanProgress(stage: "Starting duplicate scan…")
        isScanningDuplicates = true

        let options = DuplicateScanOptions(
            minFileSizeBytes: duplicateMinSizeBytes,
            skipInsidePackages: skipInsidePackages,
            maxGroups: 500
        )
        let detectorRef = self.duplicateDetector
        let reportProgress: @Sendable (DuplicateScanProgress) -> Void = { [weak self] progress in
            Task { @MainActor [weak self] in
                guard let self, self.isScanningDuplicates, self.duplicateGeneration == generation else { return }
                self.duplicateProgress = progress
            }
        }

        duplicateTask = Task { [weak self] in
            let detached = Task.detached(priority: .userInitiated) {
                try await detectorRef.findDuplicates(
                    in: targetRoot,
                    options: options,
                    onProgress: reportProgress
                )
            }
            do {
                let report = try await withTaskCancellationHandler {
                    try await detached.value
                } onCancel: {
                    detached.cancel()
                }

                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.duplicateGeneration == generation else { return }
                    self.duplicateReport = report
                    self.isScanningDuplicates = false
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard let self, self.duplicateGeneration == generation else { return }
                    self.isScanningDuplicates = false
                }
            } catch {
                await MainActor.run {
                    guard let self, self.duplicateGeneration == generation else { return }
                    self.isScanningDuplicates = false
                    self.duplicateError = error.localizedDescription
                }
            }
        }
    }

    func cancelDuplicateScan() {
        duplicateGeneration &+= 1
        duplicateTask?.cancel()
        duplicateTask = nil
        isScanningDuplicates = false
    }

    func rescanCurrentRoot() {
        if isHotspotsScan {
            startHotspotsScan()
            return
        }
        guard let url = lastScanURL ?? rootNode?.url else { return }
        startScan(url: url, maxDepth: activeScanMaxDepth, runDuplicatesAfter: false)
    }

    func chooseCustomFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Folder to Inspect (Read-Only)"
        panel.prompt = "Scan Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        if panel.runModal() == .OK, let selectedURL = panel.url {
            startScan(url: selectedURL)
        }
    }

    private func applyScanResult(_ result: ScanResult, capturedAt: Date, fromSnapshot: Bool, hotspots: Bool = false) {
        self.cancelDuplicateScan()
        self.cancelTrashPreflight()
        self.duplicateReport = nil
        self.duplicateError = nil
        self.duplicateProgress = DuplicateScanProgress()
        self.isHotspotsScan = hotspots
        self.activeScanResult = result
        self.rootNode = result.rootNode
        self.currentFolder = result.rootNode
        self.navigationStack = [result.rootNode]
        self.inaccessiblePaths = result.inaccessiblePaths
        self.skippedPermissionCount = result.skippedPermissionCount
        self.excludedCloudDriveCount = result.excludedCloudDriveCount
        self.excludedCloudDrivePaths = result.excludedCloudDrivePaths
        self.activeScanMaxDepth = result.maxDepth
        self.lastScanDuration = result.durationSeconds
        self.activeSnapshotDate = capturedAt
        self.isRestoredFromSnapshot = fromSnapshot
        self.isScanning = false
        self.activeScanTargetName = nil
        self.refreshVolumeInfo()
        self.recomputeFolderBreakdowns()
        self.recomputeFilteredItems()
        self.selectedNode = self.displayedNodes.first ?? result.rootNode.children.first
        self.updateLiveFilesystemWatcher()
    }

    func navigateInto(_ node: DiskNode) {
        guard node.isDirectory else {
            selectedNode = node
            return
        }
        if node.isShallowSummary {
            // Seamlessly perform a deep scan when the user opens a Quick Scan summary folder.
            startScan(url: node.url, maxDepth: nil, runDuplicatesAfter: false)
            return
        }
        cancelDuplicateScan()
        duplicateReport = nil
        duplicateError = nil
        if let existingIndex = navigationStack.firstIndex(where: { $0.id == node.id }) {
            navigationStack = Array(navigationStack.prefix(existingIndex + 1))
        } else {
            navigationStack.append(node)
        }
        currentFolder = node
        recomputeFolderBreakdowns()
        recomputeFilteredItems()
        selectedNode = displayedNodes.first ?? node.children.first
        if rootNode?.url.standardizedFileURL.path == "/" {
            updateLiveFilesystemWatcher()
        }
    }

    func navigateUp() {
        guard navigationStack.count > 1 else { return }
        cancelDuplicateScan()
        duplicateReport = nil
        duplicateError = nil
        navigationStack.removeLast()
        currentFolder = navigationStack.last
        recomputeFolderBreakdowns()
        recomputeFilteredItems()
        selectedNode = displayedNodes.first ?? currentFolder?.children.first
        if rootNode?.url.standardizedFileURL.path == "/" {
            updateLiveFilesystemWatcher()
        }
    }

    func navigateToBreadcrumb(index: Int) {
        guard navigationStack.indices.contains(index) else { return }
        cancelDuplicateScan()
        duplicateReport = nil
        duplicateError = nil
        navigationStack = Array(navigationStack.prefix(index + 1))
        currentFolder = navigationStack.last
        recomputeFolderBreakdowns()
        recomputeFilteredItems()
        selectedNode = displayedNodes.first ?? currentFolder?.children.first
        if rootNode?.url.standardizedFileURL.path == "/" {
            updateLiveFilesystemWatcher()
        }
    }

    func toggleCategoryFilter(_ category: FileCategory) {
        if criteria.selectedCategories.contains(category) {
            criteria.selectedCategories.remove(category)
        } else {
            criteria.selectedCategories.insert(category)
            if criteria.scope == .currentFolder {
                criteria.scope = .allMatchingFiles
            }
        }
    }

    func toggleExtensionFilter(_ ext: String) {
        let normalized = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard !normalized.isEmpty else { return }
        if criteria.selectedExtensions.contains(normalized) {
            criteria.selectedExtensions.remove(normalized)
        } else {
            criteria.selectedExtensions.insert(normalized)
            if criteria.scope == .currentFolder {
                criteria.scope = .allMatchingFiles
            }
        }
    }

    func toggleJunkCategoryFilter(_ category: JunkCategory) {
        if criteria.selectedJunkCategories.contains(category) {
            criteria.selectedJunkCategories.remove(category)
        } else {
            criteria.selectedJunkCategories.insert(category)
            criteria.onlyNotNeeded = true
            criteria.scope = .allMatchingFiles
        }
    }

    func resetFilters() {
        criteria.reset()
    }

    func revealInFinder(_ node: DiskNode) {
        let plan = FinderRevealPlanner.plan(
            for: node.url,
            isDirectory: node.isDirectory,
            isPackage: node.isPackage
        )

        // Defer one main run-loop turn so any dismissing SwiftUI contextMenu (NSMenu)
        // finishes tearing down before ClearSpace yields activation to Finder.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.yieldActivationToFinder()

                switch plan {
                case .revealItem(let url, let isHiddenFile):
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                    if isHiddenFile {
                        self.showToast("Opened folder in Finder (press ⌘⇧. to show hidden file)")
                    } else {
                        self.showToast("Revealed in Finder")
                    }
                case .openDirectoryDirectly(let url, let reason):
                    let message: String
                    switch reason {
                    case .hiddenDirectory:
                        message = "Opened hidden folder in Finder"
                    case .volumeRoot:
                        message = "Opened volume in Finder"
                    }
                    self.openDirectoryInFinder(url, successToast: message)
                case .openExistingParent(let url):
                    self.openDirectoryInFinder(url, successToast: "Item no longer exists — opened parent folder in Finder")
                }
            }
        }
    }

    func copyPath(_ node: DiskNode) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(node.url.path, forType: .string)
        showToast("Path copied to clipboard")
    }

    // MARK: - File List Multi-Selection

    var selectedNodesInList: [DiskNode] {
        selection.selectedNodes(in: displayedNodes)
    }

    var effectiveSelectedBatchNodes: [DiskNode] {
        selection.effectiveBatchNodes(in: displayedNodes)
    }

    var effectiveSelectedBytes: Int64 {
        effectiveSelectedBatchNodes.reduce(Int64(0)) { $0 + $1.allocatedSize }
    }

    func isNodeSelected(_ node: DiskNode) -> Bool {
        selection.contains(node.id)
    }

    func handleFileRowClick(_ node: DiskNode, commandPressed: Bool, shiftPressed: Bool) {
        if shiftPressed {
            selection.extendRange(to: node, in: displayedNodes, additive: commandPressed)
        } else if commandPressed {
            selection.toggle(node, in: displayedNodes)
        } else {
            selection.selectSingle(node)
        }
        syncPrimarySelectionNode()
    }

    func toggleFileRowSelection(_ node: DiskNode) {
        selection.toggle(node, in: displayedNodes)
        syncPrimarySelectionNode()
    }

    func selectAllDisplayedFiles() {
        selection.selectAll(in: displayedNodes)
        syncPrimarySelectionNode()
    }

    func clearFileSelection() {
        selection.clear()
        _primarySelectedNode = nil
    }

    func contextMenuTargets(for clickedNode: DiskNode) -> [DiskNode] {
        selection.contextMenuTargets(for: clickedNode, in: displayedNodes)
    }

    func revealNodesInFinder(_ nodes: [DiskNode]) {
        guard !nodes.isEmpty else { return }
        if nodes.count == 1 {
            revealInFinder(nodes[0])
            return
        }
        let existingURLs = nodes
            .map { $0.url.standardizedFileURL }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existingURLs.isEmpty else {
            revealInFinder(nodes[0])
            return
        }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.yieldActivationToFinder()
                NSWorkspace.shared.activateFileViewerSelecting(existingURLs)
                self.showToast("Revealed \(existingURLs.count) items in Finder")
            }
        }
    }

    func copyPaths(_ nodes: [DiskNode]) {
        guard !nodes.isEmpty else { return }
        if nodes.count == 1 {
            copyPath(nodes[0])
            return
        }
        let joined = nodes.map(\.url.path).joined(separator: "\n")
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(joined, forType: .string)
        showToast("Copied \(nodes.count) paths to clipboard")
    }

    func requestMoveToTrashForSelection() {
        let targets = effectiveSelectedBatchNodes
        guard !targets.isEmpty else { return }
        let title = targets.count == 1
            ? "Move \(targets[0].name) to Trash"
            : "Move \(targets.count) Selected Items to Trash"
        requestMoveToTrash(nodes: targets, title: title)
    }

    private func syncPrimarySelectionNode() {
        guard let primaryID = selection.primaryID else {
            _primarySelectedNode = nil
            return
        }
        _primarySelectedNode = displayedNodes.first(where: { $0.id == primaryID })
            ?? currentFolder?.children.first(where: { $0.id == primaryID })
    }

    private func reconcileSelectionWithDisplayedNodes() {
        selection.reconcile(with: displayedNodes, selectFirstIfEmpty: false)
        if let primaryID = selection.primaryID {
            if let match = displayedNodes.first(where: { $0.id == primaryID }) {
                _primarySelectedNode = match
            } else if _primarySelectedNode?.id != primaryID {
                _primarySelectedNode = nil
            }
        } else if activeViewMode == .fileList {
            _primarySelectedNode = nil
        }
    }

    // MARK: - Phase 2 Opt-In Cleanup Mode (Move to Trash Only)

    func unlockCleanupMode() {
        safetyGuard.unlockMoveToTrashMode()
        isCleanupModeUnlocked = true
        showToast("Cleanup Mode unlocked (Move to Trash only — resets on restart)")
    }

    private func cancelTrashPreflight() {
        trashPreflightGeneration &+= 1
        trashPreflightTask?.cancel()
        trashPreflightTask = nil
        isPreparingTrash = false
    }

    func lockReadOnlyMode() {
        cancelTrashPreflight()
        safetyGuard.lockReadOnlyMode()
        isCleanupModeUnlocked = false
        if !isExecutingTrash {
            pendingTrashBatch = nil
        }
        showToast("Locked back to Read-Only Safe Mode")
    }

    func requestMoveToTrash(
        nodes: [DiskNode],
        title: String = "Move Selected Items to Trash",
        keepConstraint: DuplicateKeepConstraint? = nil
    ) {
        guard isCleanupModeUnlocked else {
            showToast("Unlock Cleanup Mode in Safety Policy first")
            isSafetySheetPresented = true
            return
        }
        guard !isExecutingTrash, activeSheet == nil else {
            return
        }

        // Collapse nested folder+child selections and filter out protected system/root paths.
        let collapsedNodes = DiskTreeUpdater.collapseNestedTargets(nodes)
        var eligible: [DiskNode] = []
        var skippedProtected = 0
        let keepPath = keepConstraint?.keptURL.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()

        for node in collapsedNodes {
            let resolvedLower = node.url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
            if let keepPath, (resolvedLower == keepPath || keepPath.hasPrefix(resolvedLower + "/")) {
                showToast("Blocked: refusing to trash the designated kept duplicate copy")
                return
            }
            if safetyGuard.isProtectedPath(node.url) {
                skippedProtected += 1
            } else {
                eligible.append(node)
            }
        }

        guard !eligible.isEmpty else {
            showToast("Blocked: selected path is protected by SafetyGuard")
            return
        }

        cancelTrashPreflight()
        let generation = trashPreflightGeneration
        isPreparingTrash = true

        let targetURLs = eligible.map(\.url)
        let eligibleCopy = eligible
        let totalBytes = eligibleCopy.reduce(Int64(0)) { $0 + $1.allocatedSize }
        let formattedTotal = ByteFormatting.string(from: totalBytes)
        let disclosure = "This action WILL DELETE from current location and WILL MOVE TO TRASH \(eligibleCopy.count) item(s) totaling \(formattedTotal)."
        let skippedCount = skippedProtected

        trashPreflightTask = Task { [weak self] in
            let detached = Task.detached(priority: .userInitiated) { () -> String? in
                if let keep = keepConstraint {
                    let verified = (try? DuplicateDetector.verifyKeptCopy(keep)) == true
                    if !verified {
                        return "__STALE_DUPLICATE__"
                    }
                }
                for url in targetURLs {
                    if Task.isCancelled { return nil }
                    if let cloudItem = CloudDriveClassifier.firstCloudItem(in: url) {
                        return "Blocked: contains synced cloud folder/files (\(cloudItem.lastPathComponent))"
                    }
                }
                return nil
            }
            let checkError = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            await MainActor.run {
                guard let self, self.trashPreflightGeneration == generation else { return }
                self.isPreparingTrash = false
                guard self.isCleanupModeUnlocked, !self.isExecutingTrash, self.activeSheet == nil else {
                    return
                }
                if let checkError {
                    if checkError == "__STALE_DUPLICATE__" {
                        self.cancelDuplicateScan()
                        self.duplicateReport = nil
                        self.showToast("Blocked: kept duplicate copy changed or is missing — rescan duplicates")
                    } else {
                        self.showToast(checkError)
                    }
                    return
                }
                self.pendingTrashBatch = PendingTrashBatch(
                    title: title,
                    nodes: eligibleCopy,
                    totalBytes: totalBytes,
                    skippedProtectedCount: skippedCount,
                    disclosureStatement: disclosure,
                    keepConstraint: keepConstraint
                )
            }
        }
    }

    func confirmAndExecutePendingTrash(expectedBatchID: UUID? = nil) {
        guard let batch = pendingTrashBatch, !isExecutingTrash else { return }
        if let expectedBatchID, batch.id != expectedBatchID {
            showToast("Blocked: confirmation batch changed — please review items again")
            return
        }
        isExecutingTrash = true

        // Immediately invalidate duplicate results so stale groups can never be acted on again (CS-02).
        cancelDuplicateScan()
        duplicateReport = nil

        let request = DeletionRequest(
            targets: batch.nodes.map(\.url),
            totalBytes: batch.totalBytes,
            explicitDisclosureStatement: batch.disclosureStatement,
            userPermissionGranted: true
        )
        let itemSizes = batch.nodes.map(\.allocatedSize)
        let keepConstraint = batch.keepConstraint
        let guardRef = self.safetyGuard

        Task { [weak self] in
            let outcome: Result<TrashExecutionResult, Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    try SafeTrashExecutor.execute(
                        request: request,
                        itemSizes: itemSizes,
                        keepConstraint: keepConstraint,
                        using: guardRef
                    )
                }
            }.value

            await MainActor.run {
                guard let self else { return }
                self.isExecutingTrash = false
                self.pendingTrashBatch = nil
                self.refreshVolumeInfo()

                switch outcome {
                case .success(let result):
                    let count = result.succeeded.count
                    let bytesStr = ByteFormatting.string(from: result.totalReclaimedBytes)
                    if result.failed.isEmpty {
                        self.showToast("Moved \(count) item(s) to Trash (\(bytesStr))")
                    } else {
                        self.showToast("Moved \(count) to Trash; \(result.failed.count) failed (see Safety Audit Log)")
                    }
                    if count > 0 {
                        let removedURLs = result.succeeded.map(\.originalURL)
                        self.applyIncrementalPrune(removedURLs: removedURLs)
                    }
                case .failure(let error):
                    self.showToast(error.localizedDescription)
                }
            }
        }
    }

    // MARK: - Incremental Tree Pruning & Live FSEvents Watch

    private func applyIncrementalPrune(removedURLs: [URL]) {
        guard let existingResult = activeScanResult else {
            rescanCurrentRoot()
            return
        }

        let expiry = Date().addingTimeInterval(2.0)
        recentlyPrunedPaths = recentlyPrunedPaths.filter { $0.value > Date() }
        for url in removedURLs {
            recentlyPrunedPaths[DiskTreeUpdater.canonicalPathKey(url)] = expiry
        }

        let pruned = DiskTreeUpdater.prune(
            scanResult: existingResult,
            removedURLs: removedURLs,
            isHotspotsVirtualRoot: isHotspotsScan
        )

        guard pruned.removedNodeCount > 0 else {
            reconcileSelectionWithDisplayedNodes()
            return
        }

        let updatedResult = pruned.scanResult
        let capturedAt = Date()
        activeScanResult = updatedResult
        rootNode = updatedResult.rootNode
        navigationStack = DiskTreeUpdater.reconcileNavigationStack(navigationStack, in: updatedResult.rootNode)
        currentFolder = navigationStack.last
        activeSnapshotDate = capturedAt
        isRestoredFromSnapshot = false

        recomputeFolderBreakdowns()
        recomputeFilteredItems()
        selection.reconcile(with: displayedNodes, selectFirstIfEmpty: false)
        syncPrimarySelectionNode()

        // Persist the pruned snapshot off the main thread so relaunch stays accurate without rescanning.
        if !isHotspotsScan {
            let storeRef = self.snapshotStore
            Task { [weak self] in
                let updatedList = await Task.detached(priority: .utility) {
                    _ = try? storeRef.save(scanResult: updatedResult, capturedAt: capturedAt)
                    return storeRef.listMetadata()
                }.value
                await MainActor.run {
                    self?.savedSnapshots = updatedList
                }
            }
        }
    }

    private func stopLiveFilesystemWatcher() {
        fsEventsDebounceTask?.cancel()
        fsEventsDebounceTask = nil
        fsEventsRefreshTask?.cancel()
        fsEventsRefreshTask = nil
        pendingFSEventPaths.removeAll()
        fsWatcher.stop()
        isLiveWatching = false
    }

    private func updateLiveFilesystemWatcher() {
        stopLiveFilesystemWatcher()
        guard liveWatchEnabled, !isScanning, let root = rootNode else {
            return
        }

        let watchedURLs: [URL]
        if isHotspotsScan {
            watchedURLs = root.children.map(\.url)
        } else if root.url.standardizedFileURL.path == "/" {
            // Avoid attaching an FSEvents stream to the entire `/` root; watch the active subfolder instead.
            if let folder = currentFolder, folder.url.standardizedFileURL.path != "/" {
                watchedURLs = [folder.url]
            } else {
                return
            }
        } else {
            watchedURLs = [root.url]
        }

        guard !watchedURLs.isEmpty else { return }

        let home = NSHomeDirectory()
        let excludedPrefixes = [
            SafetyGuard.defaultAppSupportDirectoryURL().path,
            snapshotStore.directoryURL.path,
            "\(home)/Library/Saved Application State",
            "\(home)/Library/Biome",
            "\(home)/Library/Metadata",
        ]

        let started = fsWatcher.start(
            watching: watchedURLs,
            excludedPrefixes: excludedPrefixes,
            latency: 0.5
        ) { [weak self] paths in
            Task { @MainActor [weak self] in
                self?.enqueueFSEventPaths(paths)
            }
        }
        isLiveWatching = started
    }

    private func enqueueFSEventPaths(_ paths: [String]) {
        guard liveWatchEnabled, !isScanning, rootNode != nil else { return }
        let now = Date()
        recentlyPrunedPaths = recentlyPrunedPaths.filter { $0.value > now }

        for path in paths {
            let key = DiskTreeUpdater.canonicalPathKey(path: path)
            if recentlyPrunedPaths[key] != nil {
                continue
            }
            pendingFSEventPaths.insert(path)
        }
        guard !pendingFSEventPaths.isEmpty else { return }

        fsEventsDebounceTask?.cancel()
        fsEventsDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.flushPendingFSEvents()
            }
        }
    }

    private func flushPendingFSEvents() {
        guard !isScanning, !isExecutingTrash, !isPreparingTrash, activeSheet == nil else {
            return
        }
        guard let currentResult = activeScanResult, !pendingFSEventPaths.isEmpty else {
            pendingFSEventPaths.removeAll()
            return
        }
        let batchPaths = Array(pendingFSEventPaths)
        pendingFSEventPaths.removeAll()
        let generation = scanGeneration
        let hotspots = isHotspotsScan
        let scannerRef = self.scanner

        fsEventsRefreshTask?.cancel()
        fsEventsRefreshTask = Task { [weak self] in
            let updated = await Task.detached(priority: .utility) {
                await DiskTreeUpdater.applyFilesystemEvents(
                    to: currentResult,
                    eventPaths: batchPaths,
                    isHotspotsVirtualRoot: hotspots,
                    scanner: scannerRef
                )
            }.value

            guard !Task.isCancelled, let updated else { return }
            await MainActor.run {
                guard let self, self.scanGeneration == generation, !self.isScanning else { return }
                self.activeScanResult = updated
                self.rootNode = updated.rootNode
                self.navigationStack = DiskTreeUpdater.reconcileNavigationStack(self.navigationStack, in: updated.rootNode)
                self.currentFolder = self.navigationStack.last
                self.activeSnapshotDate = Date()
                self.isRestoredFromSnapshot = false
                self.refreshVolumeInfo()
                self.recomputeFolderBreakdowns()
                self.recomputeFilteredItems()
                self.selection.reconcile(with: self.displayedNodes, selectFirstIfEmpty: false)
                self.syncPrimarySelectionNode()
            }
        }
    }

    private func showToast(_ message: String) {
        statusToast = message
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.0))
            if self?.statusToast == message {
                self?.statusToast = nil
            }
        }
    }

    private func yieldActivationToFinder() {
        let finderBundleID = "com.apple.finder"
        if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: finderBundleID).first {
            NSApp.yieldActivation(to: finder)
            if finder.isHidden {
                finder.unhide()
            }
        } else {
            NSApp.yieldActivation(toApplicationWithBundleIdentifier: finderBundleID)
        }
    }

    private func openDirectoryInFinder(_ directoryURL: URL, successToast: String) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let completion: @Sendable (NSRunningApplication?, Error?) -> Void = { [weak self] _, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let error {
                    self.showToast("Could not open folder in Finder: \(error.localizedDescription)")
                } else {
                    self.showToast(successToast)
                }
            }
        }
        if let finderURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder") {
            NSWorkspace.shared.open([directoryURL], withApplicationAt: finderURL, configuration: config, completionHandler: completion)
        } else {
            NSWorkspace.shared.open(directoryURL, configuration: config, completionHandler: completion)
        }
    }

    private func recomputeFolderBreakdowns() {
        guard let folder = currentFolder else {
            categoryStats = []
            extensionStats = []
            junkSummary = .empty
            return
        }
        categoryStats = NodeFilterEngine.categoryBreakdown(for: folder)
        extensionStats = NodeFilterEngine.extensionBreakdown(for: folder, limit: 24)
        junkSummary = NodeFilterEngine.junkBreakdown(for: folder, maxItemsPerGroup: 150)
    }

    private func scheduleRecomputeFilteredItems(debounced: Bool) {
        filterTask?.cancel()
        filterGeneration &+= 1
        let generation = filterGeneration
        guard let root = rootNode, let folder = currentFolder else {
            filterResult = FilterResult(items: [], totalMatchedCount: 0, totalMatchedBytes: 0, isTruncated: false)
            return
        }
        let snapshotCriteria = criteria
        filterTask = Task { [weak self] in
            if debounced {
                try? await Task.sleep(for: .milliseconds(150))
            }
            guard !Task.isCancelled else { return }
            let computed = await Task.detached(priority: .userInitiated) {
                NodeFilterEngine.filteredItems(
                    root: root,
                    currentFolder: folder,
                    criteria: snapshotCriteria,
                    flatLimit: 500
                )
            }.value
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.filterGeneration == generation else { return }
                self.filterResult = computed
                self.reconcileSelectionWithDisplayedNodes()
            }
        }
    }

    private func recomputeFilteredItems() {
        filterTask?.cancel()
        filterGeneration &+= 1
        guard let root = rootNode, let folder = currentFolder else {
            filterResult = FilterResult(items: [], totalMatchedCount: 0, totalMatchedBytes: 0, isTruncated: false)
            reconcileSelectionWithDisplayedNodes()
            return
        }
        filterResult = NodeFilterEngine.filteredItems(
            root: root,
            currentFolder: folder,
            criteria: criteria,
            flatLimit: 500
        )
        reconcileSelectionWithDisplayedNodes()
    }
}

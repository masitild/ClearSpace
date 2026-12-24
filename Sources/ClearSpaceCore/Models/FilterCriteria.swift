import Foundation

public enum SizeFilterPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case any
    case over1MB
    case over10MB
    case over100MB
    case over500MB
    case over1GB
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .any: return "Any Size"
        case .over1MB: return "> 1 MB"
        case .over10MB: return "> 10 MB"
        case .over100MB: return "> 100 MB"
        case .over500MB: return "> 500 MB"
        case .over1GB: return "> 1 GB"
        case .custom: return "Custom…"
        }
    }

    public var minimumBytes: Int64? {
        switch self {
        case .any, .custom: return nil
        case .over1MB: return 1_000_000
        case .over10MB: return 10_000_000
        case .over100MB: return 100_000_000
        case .over500MB: return 500_000_000
        case .over1GB: return 1_000_000_000
        }
    }
}

public enum SortOption: String, CaseIterable, Identifiable, Codable, Sendable {
    case sizeDescending
    case sizeAscending
    case nameAscending
    case fileCountDescending
    case modifiedDescending
    case reclaimableDescending

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sizeDescending: return "Size (Largest First)"
        case .sizeAscending: return "Size (Smallest First)"
        case .nameAscending: return "Name (A–Z)"
        case .fileCountDescending: return "Most Items"
        case .modifiedDescending: return "Recently Modified"
        case .reclaimableDescending: return "Reclaimable Space"
        }
    }
}

public enum BrowseScope: String, CaseIterable, Identifiable, Codable, Sendable {
    case currentFolder
    case allMatchingFiles

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .currentFolder: return "Current Folder"
        case .allMatchingFiles: return "All Matching Files"
        }
    }
}

public struct FilterCriteria: Equatable, Sendable {
    public var searchQuery: String
    public var selectedCategories: Set<FileCategory>
    public var sizePreset: SizeFilterPreset
    public var customMinMB: Double?
    public var customMaxMB: Double?
    public var selectedExtensions: Set<String>
    public var customExtensionQuery: String
    public var onlyNotNeeded: Bool
    public var selectedJunkCategories: Set<JunkCategory>
    public var sortOption: SortOption
    public var scope: BrowseScope

    public init(
        searchQuery: String = "",
        selectedCategories: Set<FileCategory> = [],
        sizePreset: SizeFilterPreset = .any,
        customMinMB: Double? = nil,
        customMaxMB: Double? = nil,
        selectedExtensions: Set<String> = [],
        customExtensionQuery: String = "",
        onlyNotNeeded: Bool = false,
        selectedJunkCategories: Set<JunkCategory> = [],
        sortOption: SortOption = .sizeDescending,
        scope: BrowseScope = .currentFolder
    ) {
        self.searchQuery = searchQuery
        self.selectedCategories = selectedCategories
        self.sizePreset = sizePreset
        self.customMinMB = customMinMB
        self.customMaxMB = customMaxMB
        self.selectedExtensions = selectedExtensions
        self.customExtensionQuery = customExtensionQuery
        self.onlyNotNeeded = onlyNotNeeded
        self.selectedJunkCategories = selectedJunkCategories
        self.sortOption = sortOption
        self.scope = scope
    }

    public var effectiveMinBytes: Int64? {
        if sizePreset == .custom {
            guard let minMB = customMinMB, minMB.isFinite, minMB > 0 else { return nil }
            let clamped = min(minMB * 1_000_000.0, Double(Int64.max / 2))
            return Int64(clamped)
        }
        return sizePreset.minimumBytes
    }

    public var effectiveMaxBytes: Int64? {
        guard sizePreset == .custom, let maxMB = customMaxMB, maxMB.isFinite, maxMB > 0 else { return nil }
        let clamped = min(maxMB * 1_000_000.0, Double(Int64.max / 2))
        return Int64(clamped)
    }

    public var normalizedExtensions: Set<String> {
        var result = Set(selectedExtensions.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }.filter { !$0.isEmpty })
        let tokens = customExtensionQuery
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" })
            .map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }
            .filter { !$0.isEmpty }
        result.formUnion(tokens)
        return result
    }

    public var activeFilterCount: Int {
        var count = 0
        if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { count += 1 }
        if !selectedCategories.isEmpty { count += 1 }
        if sizePreset != .any && (effectiveMinBytes != nil || effectiveMaxBytes != nil) { count += 1 }
        if !normalizedExtensions.isEmpty { count += 1 }
        if onlyNotNeeded { count += 1 }
        if !selectedJunkCategories.isEmpty { count += 1 }
        return count
    }

    public var isActive: Bool {
        activeFilterCount > 0
    }

    public mutating func reset() {
        searchQuery = ""
        selectedCategories = []
        sizePreset = .any
        customMinMB = nil
        customMaxMB = nil
        selectedExtensions = []
        customExtensionQuery = ""
        onlyNotNeeded = false
        selectedJunkCategories = []
        scope = .currentFolder
    }
}

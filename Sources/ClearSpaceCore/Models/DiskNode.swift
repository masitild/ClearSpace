import Foundation

public final class DiskNode: Identifiable, @unchecked Sendable {
    public let id: UUID
    public let name: String
    public let url: URL
    public let isDirectory: Bool
    public let isPackage: Bool
    public let allocatedSize: Int64
    public let logicalSize: Int64
    public let fileCount: Int
    public let modificationDate: Date?
    public let fileExtension: String
    public let category: FileCategory
    public let junkClassification: JunkClassification?
    public let reclaimableSize: Int64
    public let isShallowSummary: Bool
    public let children: [DiskNode]

    public init(
        id: UUID = UUID(),
        name: String,
        url: URL,
        isDirectory: Bool,
        isPackage: Bool = false,
        allocatedSize: Int64,
        logicalSize: Int64? = nil,
        fileCount: Int,
        modificationDate: Date? = nil,
        fileExtension: String? = nil,
        category: FileCategory? = nil,
        junkClassification: JunkClassification? = nil,
        reclaimableSize: Int64? = nil,
        isShallowSummary: Bool = false,
        children: [DiskNode] = []
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.allocatedSize = max(0, allocatedSize)
        self.logicalSize = max(0, logicalSize ?? allocatedSize)
        self.fileCount = max(0, fileCount)
        self.modificationDate = modificationDate
        self.fileExtension = (fileExtension ?? (isDirectory && !isPackage ? "" : url.pathExtension)).lowercased()
        self.category = category ?? FileCategory.classify(url: url, isDirectory: isDirectory, isPackage: isPackage)
        self.junkClassification = junkClassification
        if let explicitReclaimable = reclaimableSize {
            self.reclaimableSize = max(0, explicitReclaimable)
        } else if junkClassification != nil {
            self.reclaimableSize = max(0, allocatedSize)
        } else {
            self.reclaimableSize = children.reduce(0) { $0 + $1.reclaimableSize }
        }
        self.isShallowSummary = isShallowSummary
        self.children = children
    }

    public var formattedSize: String {
        ByteFormatting.string(from: allocatedSize)
    }

    public var formattedLogicalSize: String {
        ByteFormatting.string(from: logicalSize)
    }

    public var formattedReclaimableSize: String {
        ByteFormatting.string(from: reclaimableSize)
    }

    public func percentage(of parentBytes: Int64) -> Double {
        guard parentBytes > 0 else { return 0 }
        return min(100, (Double(allocatedSize) / Double(parentBytes)) * 100.0)
    }
}

public enum ByteFormatting {
    public static func string(from bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

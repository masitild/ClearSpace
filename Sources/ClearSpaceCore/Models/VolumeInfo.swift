import Foundation

public struct VolumeInfo: Sendable, Equatable {
    public let name: String
    public let rootURL: URL
    public let totalBytes: Int64
    public let availableBytes: Int64
    public var usedBytes: Int64 { max(0, totalBytes - availableBytes) }

    public var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }

    public init(name: String, rootURL: URL, totalBytes: Int64, availableBytes: Int64) {
        self.name = name
        self.rootURL = rootURL
        self.totalBytes = max(0, totalBytes)
        self.availableBytes = max(0, availableBytes)
    }

    public static func current(for url: URL = URL(fileURLWithPath: "/")) -> VolumeInfo {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]
        if let values = try? url.resourceValues(forKeys: keys) {
            let name = values.volumeName ?? "Macintosh HD"
            let total = Int64(values.volumeTotalCapacity ?? 0)
            let available: Int64
            if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
                available = important
            } else {
                available = Int64(values.volumeAvailableCapacity ?? 0)
            }
            return VolumeInfo(name: name, rootURL: url, totalBytes: total, availableBytes: available)
        }
        return VolumeInfo(name: "Macintosh HD", rootURL: url, totalBytes: 0, availableBytes: 0)
    }
}

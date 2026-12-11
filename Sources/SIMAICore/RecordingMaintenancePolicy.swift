import Foundation

public enum RecordingMaintenancePolicy {
    public static let allowedDays = [0, 7, 30, 90, 180]
    public static func normalized(_ days: Int) -> Int {
        allowedDays.contains(days) ? days : 0
    }
    public static func eligible(id: String, lastModified: Date, now: Date, days: Int,
                                hasCheckpoint: Bool = false) -> Bool {
        let days = normalized(days)
        return days > 0 && !hasCheckpoint && UUID(uuidString: id) != nil &&
            now.timeIntervalSince(lastModified) >= Double(days) * 86_400
    }
}

/// Arrival gaps are a timing heuristic, not a count of lost PCM frames.
/// TCP can deliver delayed samples in bursts without losing any bytes.
public struct PCMGapTracker {
    public private(set) var count = 0
    public private(set) var maxGapMs = 0
    private var previous: TimeInterval?
    public init() {}
    public mutating func observe(_ now: TimeInterval) -> Bool {
        guard now.isFinite, now >= 0 else { return false }
        defer { previous = now }
        guard let previous, now >= previous else { return false }
        let gap = now - previous
        guard gap >= 0.25 else { return false }
        let ms = Int(min(gap, 86_400) * 1000)
        count += 1
        maxGapMs = max(maxGapMs, ms)
        return true
    }
}

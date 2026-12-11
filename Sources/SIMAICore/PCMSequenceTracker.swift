import Foundation

/// V2 adds an eight-byte big-endian downlink header. Uplink remains
/// unchanged. A sequence is assigned only after a full PCM read on Android,
/// so continuity cannot prove hardware capture or injection completeness.
public struct PCMSequenceTracker {
    public static let packetBytes = 648
    private var expected = 0
    private var previousMs: Int?
    public private(set) var maxSourceIntervalMs = 0
    public init() {}

    /// Both sequenced protocols share the first eight bytes; V3 adds the
    /// acknowledgment before PCM. Parse in place without rebuilding a V2 frame.
    public static func header(_ packet: [UInt8], protocolVersion: Int = 2) -> (sequence: Int, elapsedMs: Int)? {
        guard (protocolVersion == 2 && packet.count == packetBytes) ||
              (protocolVersion == 3 && packet.count == PCMUplinkAckTracker.packetBytes) else { return nil }
        func number(_ offset: Int) -> Int {
            packet[offset..<(offset + 4)].reduce(0) { ($0 << 8) | Int($1) }
        }
        return (number(0), number(4))
    }

    /// Reject impossible values, replay, or reverse time; report forward
    /// discontinuities without inventing replacement audio.
    public mutating func observe(sequence: Int, elapsedMs: Int) -> Int? {
        guard sequence >= expected, sequence <= 40_000,
              elapsedMs >= 0, elapsedMs <= 620_000,
              previousMs.map({ elapsedMs >= $0 }) ?? true else { return nil }
        let missing = sequence - expected
        expected = sequence + 1
        if let previousMs { maxSourceIntervalMs = max(maxSourceIntervalMs, elapsedMs - previousMs) }
        previousMs = elapsedMs
        return missing
    }
}

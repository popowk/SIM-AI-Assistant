import Foundation

/// V3 extends the V2 header by one cumulative big-endian 32-bit counter.
public struct PCMUplinkAckTracker {
    public static let packetBytes = 652
    public private(set) var last: Int?
    public init() {}
    public static func acknowledgedFrames(_ packet: [UInt8]) -> Int? {
        guard packet.count == packetBytes else { return nil }
        return packet[8..<12].reduce(0) { ($0 << 8) | Int($1) }
    }
    public mutating func observe(_ count: Int) -> Bool {
        guard (0...40_000).contains(count), last.map({ count >= $0 }) ?? true else { return false }
        last = count
        return true
    }
}

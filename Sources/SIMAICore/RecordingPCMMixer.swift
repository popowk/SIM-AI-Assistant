import Foundation

/// Saturating 16-bit little-endian PCM mix. Read input buffers directly and
/// allocate only the output; shorter channels contribute silence.
public enum RecordingPCMMixer {
    public static func mix(_ incoming: Data, _ outgoing: Data) -> Data {
        let length = max(incoming.count, outgoing.count)
        let count = length - length % 2
        var result = Data(count: count)
        incoming.withUnsafeBytes { (a: UnsafeRawBufferPointer) in
            outgoing.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                result.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
                    func sample(_ bytes: UnsafeRawBufferPointer, _ offset: Int) -> Int32 {
                        guard offset + 1 < bytes.count else { return 0 }
                        return Int32(Int16(bitPattern: UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)))
                    }
                    for offset in stride(from: 0, to: count, by: 2) {
                        let bits = UInt16(bitPattern: Int16(clamping: sample(a, offset) + sample(b, offset)))
                        output[offset] = UInt8(truncatingIfNeeded: bits)
                        output[offset + 1] = UInt8(truncatingIfNeeded: bits >> 8)
                    }
                }
            }
        }
        return result
    }
}

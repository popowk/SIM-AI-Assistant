import Foundation

/// Exact format produced by CallRecordingCheckpoint (no arbitrary WAV chunks).
public enum EmergencyPCMChunk {
    public static func decode(_ data: Data) -> Data? {
        guard (684...32044).contains(data.count) else { return nil }
        let bytes = [UInt8](data.prefix(44))
        func u16(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i+1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i+2) << 16 }
        let payload = data.count - 44
        guard String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF",
              u32(4) == data.count - 8,
              String(bytes: bytes[8..<16], encoding: .ascii) == "WAVEfmt ",
              u32(16) == 16, u16(20) == 1, u16(22) == 1,
              u32(24) == 16000, u32(28) == 32000, u16(32) == 2, u16(34) == 16,
              String(bytes: bytes[36..<40], encoding: .ascii) == "data",
              u32(40) == payload, payload % 640 == 0 else { return nil }
        return Data(data.dropFirst(44))
    }
}

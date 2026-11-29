import Foundation

/// Android's event and snapshot timestamps are on the same phone clock.
/// Translate their relative interval to Mac monotonic time at receipt; this
/// is an estimate, not synchronized device clocks or a network RTT measure.
public enum CallRecordingTiming {
    public static func estimatedConnectionUptime(eventMilliseconds: Int64?,
        snapshotMilliseconds: Int64?, receiptUptime: Double) -> Double? {
        guard let event = eventMilliseconds, let snapshot = snapshotMilliseconds,
              event > 0, snapshot >= event, snapshot - event <= 20_000,
              receiptUptime.isFinite, receiptUptime >= 0 else { return nil }
        let value = receiptUptime - Double(snapshot - event) / 1000
        return value >= 0 ? value : nil
    }

    /// Align only the start of the channels. No invented correction for
    /// packet loss or gaps within the PCM stream.
    public static func leadingFrames(caller: Double?, assistant: Double?,
        maximumFrames: Int = 9_250) -> (caller: Int, assistant: Int) {
        guard let caller, let assistant, caller.isFinite, assistant.isFinite,
              maximumFrames > 0 else { return (0, 0) }
        let difference = (assistant - caller) * 50
        guard difference.isFinite, abs(difference) <= Double(maximumFrames) else { return (0, 0) }
        let frames = Int(difference.rounded())
        return (max(0, -frames), max(0, frames))
    }
}

public enum SilenceHangupPolicy {
    // Never silently shorten an old enabled timeout to five seconds.
    public static func normalized(_ seconds: Int) -> Int {
        (0...5).contains(seconds) ? seconds : 0
    }
}

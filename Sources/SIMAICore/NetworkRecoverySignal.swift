/// Coalesces network restoration hints without treating them as authenticated
/// phone connectivity. The caller owns the transport and call-safety gates.
public struct NetworkRecoverySignal: Sendable {
    private var lastAvailable: Bool?
    private var pending = false

    public init() {}

    public mutating func observe(available: Bool, pathChanged: Bool = false) {
        if !available { pending = false }
        else if lastAvailable == false || (lastAvailable == true && pathChanged) { pending = true }
        lastAvailable = available
    }

    public mutating func takeIfReady(eligible: Bool) -> Bool {
        guard eligible, pending else { return false }
        pending = false
        return true
    }

    public mutating func clearPending() {
        pending = false
    }
}

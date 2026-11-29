/// A manually requested pickup may start local reception only for the
/// exact observed ring and its immediately following connected event.
public enum LocalPickupPolicy {
    public static func matchesRing(session: String, sequence: Int,
                                   ringSession: String, ringSequence: Int) -> Bool {
        !session.isEmpty && session == ringSession && ringSequence > 0 && sequence == ringSequence
    }

    public static func matchesConnectedCall(session: String, sequence: Int,
                                            ringSession: String, ringSequence: Int) -> Bool {
        !session.isEmpty && session == ringSession && ringSequence > 0 &&
            ringSequence < Int.max && sequence == ringSequence + 1
    }
}

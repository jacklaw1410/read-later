import ReadLaterCore

public enum MissCard {
    public static func showsOffer(kind: MissKind, packInstalled: Bool, isOnline: Bool, offerDeclined: Bool) -> Bool {
        kind != .noNetwork && !packInstalled && isOnline && !offerDeclined
    }

    public static func showsSearch(kind: MissKind, packInstalled: Bool, isOnline: Bool, offerDeclined: Bool) -> Bool {
        isOnline && kind != .noNetwork
            && !showsOffer(kind: kind, packInstalled: packInstalled, isOnline: isOnline, offerDeclined: offerDeclined)
            && (packInstalled || offerDeclined)
    }
}

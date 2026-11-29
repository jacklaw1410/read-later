import ReadLaterCore

/// Which secondary action the miss card offers. Pure, so the four
/// online/offline x pack-installed cells need no view.
public enum MissCard {
    /// The offer renders once: pack absent, network up, never declined, and a
    /// state where a pack could help.
    public static func showsOffer(kind: MissKind, packInstalled: Bool, isOnline: Bool, offerDeclined: Bool) -> Bool {
        kind != .noNetwork && !packInstalled && isOnline && !offerDeclined
    }

    /// The web search is a second, deliberate tap. Never offline, never beside
    /// the offer: one secondary action per card.
    public static func showsSearch(kind: MissKind, packInstalled: Bool, isOnline: Bool, offerDeclined: Bool) -> Bool {
        isOnline && kind != .noNetwork
            && !showsOffer(kind: kind, packInstalled: packInstalled, isOnline: isOnline, offerDeclined: offerDeclined)
            && (packInstalled || offerDeclined)
    }
}

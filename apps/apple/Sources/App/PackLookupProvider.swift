import ReadLaterCore

@MainActor
final class PackLookupProvider: LookupProvider {
    private let system: any LookupProvider
    private let packs: any CapabilityPacks

    init(packs: any CapabilityPacks, system: any LookupProvider) {
        self.packs = packs
        self.system = system
    }

    func lookup(_ word: String) async -> LookupOutcome {
        guard TokenShape.shape(of: word) == .word else { return .miss(.notAWord) }
        if case let .hit(result) = await system.lookup(word) {
            return .hit(result)
        }
        if let entry = packs.lookup(word) {
            return .hit(entry)
        }
        return .miss(.notInDictionary)
    }
}

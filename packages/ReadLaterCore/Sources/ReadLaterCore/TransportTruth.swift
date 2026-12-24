import Foundation

public enum TransportTruth {
    public static func needsReconcile(state: SpeechState, hasLiveUtterances: Bool) -> Bool {
        state == .speaking && !hasLiveUtterances
    }
}

import Foundation

public enum Appearance: String, CaseIterable, Sendable {
    case system
    case light
    case dark

    public static let storageKey = "rl-appearance"

    public var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    public static func stored(in defaults: UserDefaults = .standard) -> Appearance {
        defaults.string(forKey: storageKey).flatMap(Appearance.init(rawValue:)) ?? .system
    }
}

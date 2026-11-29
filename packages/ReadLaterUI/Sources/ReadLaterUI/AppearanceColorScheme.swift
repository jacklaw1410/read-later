#if canImport(SwiftUI)

import SwiftUI

extension Appearance {
    /// What the root hands to `preferredColorScheme`. `nil` follows the OS.
    public var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

#endif

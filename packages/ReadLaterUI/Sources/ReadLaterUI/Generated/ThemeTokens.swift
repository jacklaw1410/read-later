import SwiftUI

public extension Theme {

    static let paper = themedColor(light: 0xFFFCF7, dark: 0x121417)
    static let paperHex: (light: UInt32, dark: UInt32) = (0xFFFCF7, 0x121417)

    static let surface = themedColor(light: 0xFFFFFF, dark: 0x1E2226)
    static let surfaceHex: (light: UInt32, dark: UInt32) = (0xFFFFFF, 0x1E2226)

    static let surfaceRaised = themedColor(light: 0xFFF7ED, dark: 0x262B31)
    static let surfaceRaisedHex: (light: UInt32, dark: UInt32) = (0xFFF7ED, 0x262B31)

    static let ink = themedColor(light: 0x191C1F, dark: 0xE8E6E1)
    static let inkHex: (light: UInt32, dark: UInt32) = (0x191C1F, 0xE8E6E1)

    static let inkSecondary = themedColor(light: 0x5B6570, dark: 0xA8B0B8)
    static let inkSecondaryHex: (light: UInt32, dark: UInt32) = (0x5B6570, 0xA8B0B8)

    static let line = themedColor(light: 0xE7E0D9, dark: 0x333A42)
    static let lineHex: (light: UInt32, dark: UInt32) = (0xE7E0D9, 0x333A42)

    static let brand = themedColor(light: 0x334E68, dark: 0x7FB3D5)
    static let brandHex: (light: UInt32, dark: UInt32) = (0x334E68, 0x7FB3D5)

    static let actionFill = themedColor(light: 0x334E68, dark: 0x2C4A63)
    static let actionFillHex: (light: UInt32, dark: UInt32) = (0x334E68, 0x2C4A63)

    static let actionInk = themedColor(light: 0xFFFFFF, dark: 0xFFFFFF)
    static let actionInkHex: (light: UInt32, dark: UInt32) = (0xFFFFFF, 0xFFFFFF)

    static let ghostFill = themedColor(light: 0xFFFFFF, dark: 0x242A30)
    static let ghostFillHex: (light: UInt32, dark: UInt32) = (0xFFFFFF, 0x242A30)

    static let currentWordBg = themedColor(light: 0xFDE68A, dark: 0x854D0E)
    static let currentWordBgHex: (light: UInt32, dark: UInt32) = (0xFDE68A, 0x854D0E)

    static let currentWordInk = themedColor(light: 0x78350F, dark: 0xFDE68A)
    static let currentWordInkHex: (light: UInt32, dark: UInt32) = (0x78350F, 0xFDE68A)

    static let pausedWash = themedColor(light: 0xE8D9B0, dark: 0x4A4030)
    static let pausedWashHex: (light: UInt32, dark: UInt32) = (0xE8D9B0, 0x4A4030)

    static let pausedRing = themedColor(light: 0x8A6D1B, dark: 0xC9A94E)
    static let pausedRingHex: (light: UInt32, dark: UInt32) = (0x8A6D1B, 0xC9A94E)

    static let selection = themedColor(light: 0xDCE9F5, dark: 0x2C4A66)
    static let selectionHex: (light: UInt32, dark: UInt32) = (0xDCE9F5, 0x2C4A66)

    static let savedMark = themedColor(light: 0x9A3412, dark: 0xFDBA74)
    static let savedMarkHex: (light: UInt32, dark: UInt32) = (0x9A3412, 0xFDBA74)

    static let savedWash = themedColor(light: 0xFFF0E6, dark: 0x3A2A1F)
    static let savedWashHex: (light: UInt32, dark: UInt32) = (0xFFF0E6, 0x3A2A1F)

    static let skipSurface = themedColor(light: 0xF7F3EC, dark: 0x1B1F24)
    static let skipSurfaceHex: (light: UInt32, dark: UInt32) = (0xF7F3EC, 0x1B1F24)

    static let skipBorder = themedColor(light: 0xE7E0D9, dark: 0x2C333A)
    static let skipBorderHex: (light: UInt32, dark: UInt32) = (0xE7E0D9, 0x2C333A)

    static let skipInk = themedColor(light: 0x191C1F, dark: 0xC9CDD2)
    static let skipInkHex: (light: UInt32, dark: UInt32) = (0x191C1F, 0xC9CDD2)

    static let chipSurface = themedColor(light: 0xEFE7D3, dark: 0x2E2A20)
    static let chipSurfaceHex: (light: UInt32, dark: UInt32) = (0xEFE7D3, 0x2E2A20)

    static let chipInk = themedColor(light: 0x7A6A3A, dark: 0xD8C48C)
    static let chipInkHex: (light: UInt32, dark: UInt32) = (0x7A6A3A, 0xD8C48C)

    static let chipBorder = themedColor(light: 0xE0D3B0, dark: 0x453D2A)
    static let chipBorderHex: (light: UInt32, dark: UInt32) = (0xE0D3B0, 0x453D2A)

    static let inlineCodeSurface = themedColor(light: 0xF1EDE4, dark: 0x23282E)
    static let inlineCodeSurfaceHex: (light: UInt32, dark: UInt32) = (0xF1EDE4, 0x23282E)

    static let coincidenceRing = themedColor(light: 0xB45309, dark: 0xF59E0B)
    static let coincidenceRingHex: (light: UInt32, dark: UInt32) = (0xB45309, 0xF59E0B)

    static let scrim = themedColor(light: 0x191C1F, dark: 0x000000).opacity(0.28)
    static let scrimHex: (light: UInt32, dark: UInt32) = (0x191C1F, 0x000000)

    static let holdSurface = themedColor(light: 0xFFF0E6, dark: 0x3A2A1F)
    static let holdSurfaceHex: (light: UInt32, dark: UInt32) = (0xFFF0E6, 0x3A2A1F)

    static let holdInk = themedColor(light: 0x9A3412, dark: 0xFDBA74)
    static let holdInkHex: (light: UInt32, dark: UInt32) = (0x9A3412, 0xFDBA74)

    static let holdBorder = themedColor(light: 0xFDBA74, dark: 0x7C4A1E)
    static let holdBorderHex: (light: UInt32, dark: UInt32) = (0xFDBA74, 0x7C4A1E)

    static func body() -> Font { .system(size: 19, weight: .regular, design: .serif) }
    static let bodySize: CGFloat = 19
    static let bodyLine: CGFloat = 31

    static func title() -> Font { .system(size: 28, weight: .semibold, design: .serif) }
    static let titleSize: CGFloat = 28
    static let titleLine: CGFloat = 34

    static func heading() -> Font { .system(size: 22, weight: .semibold, design: .serif) }
    static let headingSize: CGFloat = 22

    static func caption() -> Font { .system(size: 13, weight: .regular, design: .default) }
    static let captionSize: CGFloat = 13

    static func player() -> Font { .system(size: 15, weight: .regular, design: .default).monospacedDigit() }
    static let playerSize: CGFloat = 15

    static func lookupWord() -> Font { .system(size: 22, weight: .medium, design: .serif) }
    static let lookupWordSize: CGFloat = 22

    static func gloss() -> Font { .system(size: 17, weight: .regular, design: .default) }
    static let glossSize: CGFloat = 17

    static func chip() -> Font { .system(size: 10, weight: .bold, design: .monospaced) }
    static let chipSize: CGFloat = 10
    static let chipTracking: CGFloat = 0.88

    static func eyebrow() -> Font { .system(size: 11, weight: .bold, design: .monospaced) }
    static let eyebrowSize: CGFloat = 11
    static let eyebrowTracking: CGFloat = 0.88

    static func code() -> Font { .system(size: 12, weight: .regular, design: .monospaced) }
    static let codeSize: CGFloat = 12

    static func footnote() -> Font { .system(size: 14, weight: .regular, design: .default) }
    static let footnoteSize: CGFloat = 14

    static func mono() -> Font { .system(size: 11, weight: .regular, design: .monospaced) }
    static let monoSize: CGFloat = 11

    static func icon() -> Font { .system(size: 20, weight: .medium, design: .default) }
    static let iconSize: CGFloat = 20

    static let inlineGap: CGFloat = 4

    static let controlGap: CGFloat = 8

    static let stackGap: CGFloat = 12

    static let paragraphGap: CGFloat = 16

    static let screenGutter: CGFloat = 20

    static let sheetGutter: CGFloat = 24

    static let breathingRoom: CGFloat = 32

    static let chipRadius: CGFloat = 4

    static let innerRadius: CGFloat = 8

    static let buttonRadius: CGFloat = 10

    static let cardRadius: CGFloat = 12

    static let sheetRadius: CGFloat = 16

    static let pillRadius: CGFloat = 999

    static let playerBar: CGFloat = 58

    static let chrome: CGFloat = 44

    static let stageMarker: CGFloat = 8

    static let stageMarkerBox: CGFloat = 16

    static let sheetHeader: CGFloat = 58

    static let minTarget: CGFloat = 44

    static let maxLineWidth: CGFloat = 640

    static let bodyLineSpacing: CGFloat = 12
}

public enum ThemeMotion {
    public static let wash = Animation.linear(duration: 0.150)

    public static let sheet = Animation.timingCurve(0.42, 0, 0.58, 1, duration: 0.180)

    public static let screen = Animation.timingCurve(0.42, 0, 0.58, 1, duration: 0.180)

    public static let entryProgress = Animation.timingCurve(0.42, 0, 0.58, 1, duration: 0.300)

    public static let entryBreathe = Animation.timingCurve(0.42, 0, 0.58, 1, duration: 1.800)

}

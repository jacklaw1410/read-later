enum VisualTolerance {
    static let suiteWide: Float = 0.99

    static let perCaseOverrides: [String: Float] = [:]

    static func precision(for caseName: String) -> Float {
        perCaseOverrides[caseName] ?? suiteWide
    }
}

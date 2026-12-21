/// Suite-wide visual tolerance. A per-case override belongs in
/// `VisualTolerance.perCaseOverrides` and MUST carry a trailing comment that
/// explains why the case cannot be deterministic at the suite precision.
enum VisualTolerance {
    /// Passed as both `precision` and `perceptualPrecision` to
    /// swift-snapshot-testing. `0.99` requires at least 99% of pixels to stay
    /// within a Delta-E threshold of 1, so layout and colour regressions fail
    /// while sub-pixel anti-aliasing noise does not.
    static let suiteWide: Float = 0.99

    static let perCaseOverrides: [String: Float] = [:]

    static func precision(for caseName: String) -> Float {
        perCaseOverrides[caseName] ?? suiteWide
    }
}

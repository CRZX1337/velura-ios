import SwiftUI

/// Scales an explicit point size with the system Dynamic Type ratios.
///
/// `@ScaledMetric` reads the UI content-size category directly, which meant the
/// layout could not be exercised from `.dynamicTypeSize(_:)` — the environment
/// value is what both the system and the screenshot harness set. The ratios are
/// the HIG body steps: Large = 1.0, AX5 ≈ 3.1. The previous table stopped at
/// 2.08, which is why accessibility text under-scaled everywhere.
struct AdaptiveFont: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let size: CGFloat
    var weight: Font.Weight = .regular
    var design: Font.Design = .default
    var usesMonospacedDigits = false

    func monospacedDigit() -> Self {
        var copy = self
        copy.usesMonospacedDigits = true
        return copy
    }

    func body(content: Content) -> some View {
        let font = Font.system(
            size: size * dynamicTypeSize.veluraTypeScale,
            weight: weight,
            design: design
        )
        content.font(usesMonospacedDigits ? font.monospacedDigit() : font)
    }
}

extension DynamicTypeSize {
    /// Body-text ratios from the Human Interface Guidelines.
    var veluraTypeScale: CGFloat {
        switch self {
        case .xSmall: 0.82
        case .small: 0.88
        case .medium: 0.94
        case .large: 1
        case .xLarge: 1.12
        case .xxLarge: 1.24
        case .xxxLarge: 1.35
        case .accessibility1: 1.65
        case .accessibility2: 1.94
        case .accessibility3: 2.35
        case .accessibility4: 2.76
        case .accessibility5: 3.12
        @unknown default: 1
        }
    }
}

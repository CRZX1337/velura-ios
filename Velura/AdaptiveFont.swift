import SwiftUI

/// Scales an explicit point size with the system's Dynamic Type curve.
///
/// The previous version multiplied by a hand-written table that topped out at
/// 2.08, while the system reaches roughly 3.1 at AX5 — so accessibility text
/// under-scaled on every screen that used it.
struct AdaptiveFont: ViewModifier {
    @ScaledMetric private var scaledSize: CGFloat
    private let weight: Font.Weight
    private let design: Font.Design
    private var usesMonospacedDigits = false

    init(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) {
        _scaledSize = ScaledMetric(wrappedValue: size, relativeTo: .body)
        self.weight = weight
        self.design = design
    }

    func monospacedDigit() -> Self {
        var copy = self
        copy.usesMonospacedDigits = true
        return copy
    }

    func body(content: Content) -> some View {
        let font = Font.system(size: scaledSize, weight: weight, design: design)
        content.font(usesMonospacedDigits ? font.monospacedDigit() : font)
    }
}

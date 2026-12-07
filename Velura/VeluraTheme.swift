import SwiftUI

/// The single source of design decisions. Screens read colours through
/// `SpeedometerStyle` and spacing/radii from here; no literal radii in views.
enum VeluraTheme {
    enum Radius {
        static let sheet: CGFloat = 28
        static let card: CGFloat = 20
        static let thumbnail: CGFloat = 14
        static let control: CGFloat = 12
    }

    enum Spacing {
        static let hairline: CGFloat = 4
        static let tight: CGFloat = 8
        static let gutter: CGFloat = 20
        static let section: CGFloat = 24
        static let page: CGFloat = 32
    }

    /// Type scale. Explicit sizes go through `AdaptiveFont`, which now follows
    /// the system curve; these constants only keep the steps consistent.
    enum Typography {
        static let display: CGFloat = 96
        static let title: CGFloat = 28
        static let sectionTitle: CGFloat = 22
        static let body: CGFloat = 17
        static let callout: CGFloat = 15
        static let caption: CGFloat = 13
        static let label: CGFloat = 11

        /// Nothing in the app may render below this.
        static let floor: CGFloat = 11
    }

    /// Semantic colours. Only these three carry meaning; everything else is
    /// text or surface.
    enum Color {
        static var accent: SwiftUI.Color { AppAppearance.shared.accent }
        static var warning: SwiftUI.Color { AppAppearance.shared.warning }
        static var success: SwiftUI.Color { AppAppearance.shared.mint }
        static var surface: SwiftUI.Color { AppAppearance.shared.foreground.opacity(0.06) }
        static var hairline: SwiftUI.Color { AppAppearance.shared.foreground.opacity(0.10) }
    }
}

/// Backwards-compatible facade used across the app.
enum SpeedometerStyle {
    static var background: Color { AppAppearance.shared.background }
    static var foreground: Color { AppAppearance.shared.foreground }
    static var secondary: Color { AppAppearance.shared.secondary }
    static var accent: Color { AppAppearance.shared.accent }
    static var accentForeground: Color { AppAppearance.shared.accentForeground }
    static var mint: Color { AppAppearance.shared.mint }
    static var warning: Color { AppAppearance.shared.warning }
    static var deepAccent: Color { AppAppearance.shared.deepAccent }
}

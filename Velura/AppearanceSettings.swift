import SwiftUI
import UIKit

// Appearance, palette and dial state shared by every screen.
enum AppearanceTheme: String, CaseIterable, Identifiable {
    case midnight

    /// One brand palette. The five retired themes decode onto it instead of
    /// silently resetting an install that still has one saved.
    init?(rawValue: String) {
        self = .midnight
    }

    var id: String { rawValue }

    var title: String { "Midnight" }

    var background: Color { Color(red: 0.025, green: 0.043, blue: 0.067) }
    var secondary: Color { Color(red: 0.63, green: 0.70, blue: 0.77) }
    var accent: Color { Color(red: 0.27, green: 0.79, blue: 0.98) }
    var mint: Color { Color(red: 0.34, green: 0.91, blue: 0.73) }
    var foreground: Color { .white }
    var accentForeground: Color { Color(red: 0.02, green: 0.12, blue: 0.16) }
    var warning: Color { Color(red: 1.0, green: 0.34, blue: 0.31) }
    var deepAccent: Color { Color(red: 0.07, green: 0.40, blue: 0.53) }
    var colorScheme: ColorScheme { .dark }

    func foreground(on color: Color) -> Color {
        contrastingForeground(for: color)
    }
}

enum SpeedometerDialStyle: String, CaseIterable, Identifiable {
    case classic
    case minimal
    case digitalHUD

    /// Three instruments. Retired styles stay decodable and land on the closest
    /// survivor, so old preferences, saved drives and Live Activity payloads
    /// keep loading instead of silently resetting.
    init?(rawValue: String) {
        switch rawValue {
        case "classic": self = .classic
        case "minimal": self = .minimal
        case "digitalHUD": self = .digitalHUD
        case "sport", "fullCircle": self = .classic
        case "twinRing", "segmentedRing": self = .minimal
        case "segmentedLED", "verticalBar": self = .digitalHUD
        default: return nil
        }
    }

    static let curated: [SpeedometerDialStyle] = [.classic, .minimal, .digitalHUD]

    var curatedTitle: String {
        switch self {
        case .classic: "Arc"
        case .minimal: "Ring"
        case .digitalHUD: "Digital"
        }
    }

    var id: String { rawValue }

    var title: String { curatedTitle }

    var trackWidth: CGFloat {
        switch self {
        case .classic: 10
        case .minimal: 7
        case .digitalHUD: 8
        }
    }

    var tickCount: Int {
        switch self {
        case .classic: 40
        case .minimal: 12
        case .digitalHUD: 0
        }
    }

    var majorTickInterval: Int {
        switch self {
        case .classic: 10
        case .minimal: 6
        case .digitalHUD: 1
        }
    }

    var labelCount: Int {
        switch self {
        case .classic: 5
        case .minimal: 3
        case .digitalHUD: 0
        }
    }

    var showsTicks: Bool {
        switch self {
        case .classic: true
        case .minimal, .digitalHUD: false
        }
    }
}

enum AppAppearanceMode: String, CaseIterable, Identifiable {
    case light
    case dark
    case system

    var id: String { rawValue }

    static var uiCases: [AppAppearanceMode] { [.system, .light, .dark] }

    var title: String {
        switch self {
        case .light: "Light"
        case .dark: "Dark"
        case .system: "System"
        }
    }
}

final class AppAppearance: ObservableObject {
    static let shared = AppAppearance()

    @Published var theme: AppearanceTheme {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: Self.themeStorageKey) }
    }

    @Published var appearanceMode: AppAppearanceMode {
        didSet { UserDefaults.standard.set(appearanceMode.rawValue, forKey: Self.appearanceModeStorageKey) }
    }

    @Published var dialStyle: SpeedometerDialStyle {
        didSet { UserDefaults.standard.set(dialStyle.rawValue, forKey: Self.dialStorageKey) }
    }

    private static let themeStorageKey = "speedometer.appearance.theme"
    private static let appearanceModeStorageKey = "speedometer.appearance.mode"
    private static let dialStorageKey = "speedometer.appearance.dialStyle"
    private static let legacyCustomColorsStorageKey = "speedometer.appearance.customColors"

    private init() {
        let defaults = UserDefaults.standard
        let savedTheme = defaults.string(forKey: Self.themeStorageKey) ?? ""
        let savedMode = AppAppearanceMode(rawValue: defaults.string(forKey: Self.appearanceModeStorageKey) ?? "") ?? .system
        // "daylight" was the retired light palette; it meant Light appearance.
        let restoredMode: AppAppearanceMode = savedTheme == "daylight" ? .light : savedMode
        theme = .midnight
        defaults.set(AppearanceTheme.midnight.rawValue, forKey: Self.themeStorageKey)
        appearanceMode = restoredMode
        defaults.set(restoredMode.rawValue, forKey: Self.appearanceModeStorageKey)
        dialStyle = SpeedometerDialStyle(rawValue: defaults.string(forKey: Self.dialStorageKey) ?? "") ?? .classic
        defaults.removeObject(forKey: Self.legacyCustomColorsStorageKey)
    }

    var preferredColorScheme: ColorScheme? {
        switch appearanceMode {
        case .light: .light
        case .dark: .dark
        case .system: nil
        }
    }

    var background: Color {
        switch appearanceMode {
        case .light: .white
        case .dark: Color(red: 0.035, green: 0.039, blue: 0.047)
        case .system: Color(uiColor: .systemBackground)
        }
    }

    var foreground: Color {
        switch appearanceMode {
        case .light: Color(red: 0.10, green: 0.12, blue: 0.15)
        case .dark: .white
        case .system: .primary
        }
    }

    var secondary: Color {
        switch appearanceMode {
        case .light: Color(red: 0.34, green: 0.37, blue: 0.41)
        case .dark: Color(red: 0.66, green: 0.69, blue: 0.73)
        case .system: .secondary
        }
    }

    var accent: Color {
        switch appearanceMode {
        case .light: Color(red: 0.10, green: 0.38, blue: 0.75)
        case .dark: Color(red: 0.29, green: 0.57, blue: 0.98)
        case .system: Color(uiColor: .systemBlue)
        }
    }

    var accentForeground: Color {
        switch appearanceMode {
        case .light, .dark, .system: .white
        }
    }

    var mint: Color {
        switch appearanceMode {
        case .light: Color(red: 0.10, green: 0.46, blue: 0.33)
        case .dark: Color(red: 0.32, green: 0.84, blue: 0.63)
        case .system: Color(uiColor: .systemGreen)
        }
    }

    var warning: Color {
        switch appearanceMode {
        case .light: Color(red: 0.72, green: 0.16, blue: 0.13)
        case .dark: Color(red: 1.0, green: 0.36, blue: 0.33)
        case .system: Color(uiColor: .systemRed)
        }
    }

    var deepAccent: Color {
        switch appearanceMode {
        case .light: Color(red: 0.06, green: 0.30, blue: 0.60)
        case .dark: Color(red: 0.10, green: 0.42, blue: 0.72)
        case .system: Color(uiColor: .systemBlue)
        }
    }
}

private func relativeLuminance(of color: Color) -> Double {
    let uiColor = UIColor(color)
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var opacity: CGFloat = 0
    guard uiColor.getRed(&red, green: &green, blue: &blue, alpha: &opacity) else { return 0 }

    func linearized(_ component: Double) -> Double {
        component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
    }

    return 0.2126 * linearized(Double(red))
        + 0.7152 * linearized(Double(green))
        + 0.0722 * linearized(Double(blue))
}

private func contrastingForeground(for color: Color) -> Color {
    let luminance = relativeLuminance(of: color)
    let whiteContrast = 1.05 / (luminance + 0.05)
    let blackContrast = (luminance + 0.05) / 0.05
    return whiteContrast >= blackContrast ? .white : .black
}

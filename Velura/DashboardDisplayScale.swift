import SwiftUI

/// Scale of the dashboard gauge and its numeric readout, chosen in Settings.
enum DashboardDisplayScale: String, CaseIterable, Identifiable, Hashable {
    case compact
    case standard
    case prominent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compact: "Compact"
        case .standard: "Standard"
        case .prominent: "Prominent"
        }
    }

    var readoutMultiplier: CGFloat {
        switch self {
        case .compact: 0.86
        case .standard: 1
        case .prominent: 1.14
        }
    }
}

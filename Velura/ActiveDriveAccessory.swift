import SwiftUI

// The native "expanding bar" from the bottom-accessory pattern: one compact
// glass row above the tab bar while a drive is running. Tapping the row opens
// the cockpit; the trailing button pauses or resumes without leaving the tab.

struct ActiveDriveAccessory: View {
    @ObservedObject var model: SpeedometerModel
    let onOpen: () -> Void

    @AppStorage("speedometer.usesMiles") private var usesMiles = false
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    private var unit: String { usesMiles ? "mph" : "km/h" }
    private var distanceUnit: String { usesMiles ? "mi" : "km" }
    private var speed: Double { usesMiles ? model.displaySpeedKmh * 0.621371 : model.displaySpeedKmh }
    private var distance: Double { usesMiles ? model.distanceKm * 0.621371 : model.distanceKm }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 12) {
                Button(action: onOpen) {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(model.isSessionActive ? SpeedometerStyle.mint : Color.orange)
                            .frame(width: 8, height: 8)

                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(Int(speed.rounded())) \(unit)")
                                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                                .foregroundStyle(SpeedometerStyle.foreground)
                                .contentTransition(.numericText(value: speed))
                                .animation(.smooth(duration: 0.25), value: speed)

                            Text(subtitle(at: context.date))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(SpeedometerStyle.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 8)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Active drive, \(Int(speed.rounded())) \(unit), \(subtitle(at: context.date))")
                .accessibilityHint("Opens the Drive Mode cockpit")

                Button {
                    if model.isSessionActive {
                        model.pauseSession()
                    } else {
                        model.startSession()
                    }
                } label: {
                    Image(systemName: model.isSessionActive ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(SpeedometerStyle.foreground)
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                }
                .buttonStyle(.glass)
                .accessibilityLabel(model.isSessionActive ? "Pause drive" : "Resume drive")
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
        }
    }

    private func subtitle(at date: Date) -> String {
        let elapsed = durationText(model.elapsedTime(at: date))
        if !model.isSessionActive {
            return "Paused · \(elapsed)"
        }
        if placement == .expanded {
            return "\(elapsed) · \(String(format: "%.1f", distance)) \(distanceUnit)"
        }
        return "Recording · \(elapsed)"
    }

    private func durationText(_ duration: TimeInterval) -> String {
        let total = max(0, Int(duration))
        if total < 3600 {
            return String(format: "%d:%02d", total / 60, total % 60)
        }
        return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}

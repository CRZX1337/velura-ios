import ActivityKit
import SwiftUI
import WidgetKit

/// One brand palette; payload carries only layout/drive values, not theme names.
private struct DrivePalette {
    let accent = Color(red: 0.32, green: 0.80, blue: 0.99)
    let mint = Color(red: 0.36, green: 0.89, blue: 0.70)
    let warning = Color(red: 1.0, green: 0.45, blue: 0.38)
}

private func driveStatusText(isStale: Bool, isEnded: Bool, isRunning: Bool) -> String {
    if isStale { return "Data stale" }
    if isEnded { return "Completed" }
    return isRunning ? "Driving" : "Paused"
}

private func gpsStatusText(_ freshness: VeluraDriveActivityAttributes.ContentState.GPSFreshness) -> String {
    switch freshness {
    case .good: "GPS locked"
    case .searching: "Searching for GPS"
    case .stale: "GPS signal stale"
    case .unreliable: "GPS data unreliable"
    case .unavailable: "GPS unavailable"
    }
}

private func gpsShortText(_ freshness: VeluraDriveActivityAttributes.ContentState.GPSFreshness) -> String {
    switch freshness {
    case .good: "Locked"
    case .searching: "Searching"
    case .stale: "Stale"
    case .unreliable: "Unreliable"
    case .unavailable: "Unavailable"
    }
}

private func gpsStatusColor(
    _ freshness: VeluraDriveActivityAttributes.ContentState.GPSFreshness,
    palette: DrivePalette
) -> Color {
    switch freshness {
    case .good: palette.mint
    case .searching: palette.accent
    case .stale, .unavailable, .unreliable: palette.warning
    }
}

private func durationText(for state: VeluraDriveActivityAttributes.ContentState) -> Text {
    if state.isRunning && !state.isEnded {
        // Text(_:style:.timer) statt Text(timerInterval:) – der Intervall-Text wird
        // in Live Activities vom System als eigene Schicht gerendert und dabei aus
        // dem VStack gerissen, sodass die Dauer neben der Einheit landete.
        let anchor = state.updatedAt.addingTimeInterval(-max(0, state.elapsedSeconds))
        return Text(anchor, style: .timer)
    }
    return Text(formattedDuration(state.elapsedSeconds))
}

private func formattedDuration(_ interval: TimeInterval) -> String {
    let totalSeconds = max(0, Int(interval))
    let hours = totalSeconds / 3_600
    let minutes = (totalSeconds % 3_600) / 60
    let seconds = totalSeconds % 60
    return hours > 0
        ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
        : String(format: "%d:%02d", minutes, seconds)
}

private struct LockScreenDriveActivityView: View {
    let context: ActivityViewContext<VeluraDriveActivityAttributes>

    private var state: VeluraDriveActivityAttributes.ContentState { context.state }
    private var isStale: Bool { context.isStale && !state.isEnded }
    private var palette: DrivePalette { DrivePalette() }
    private var distanceUnit: String { state.usesMiles ? "mi" : "km" }
    private var speedUnit: String { state.usesMiles ? "mph" : "km/h" }
    private var conversion: Double { state.usesMiles ? 0.621371 : 1 }
    private var speed: Int { Int((state.speedKmh * conversion).rounded()) }
    private var topSpeed: Int { Int((state.topSpeedKmh * conversion).rounded()) }
    private var distanceText: String { String(format: "%.1f %@", state.distanceKm * conversion, distanceUnit) }
    private var progress: Double {
        guard state.dialMaximum > 0 else { return 0 }
        return min(max(state.speedKmh * conversion / state.dialMaximum, 0), 1)
    }
    private var displayScale: CGFloat {
        switch state.displayScaleRawValue {
        case "compact": 0.88
        case "prominent": 1.08
        default: 1
        }
    }
    private var statusText: String {
        driveStatusText(isStale: isStale, isEnded: state.isEnded, isRunning: state.isRunning)
    }
    private var statusColor: Color {
        if isStale { return palette.warning }
        return (state.isRunning && !state.isEnded) ? palette.mint : Color.secondary
    }
    private var speedCaption: String {
        if isStale { return "Last known speed" }
        return state.isEnded ? "Final speed" : "Current speed"
    }
    private var gpsColor: Color {
        gpsStatusColor(state.gpsFreshness, palette: palette)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header

            HStack(alignment: .top, spacing: 6) {
                Text("\(speed)")
                    .font(.system(size: 40 * displayScale, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(isStale ? Color.secondary : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(speedUnit)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)

                Spacer(minLength: 8)
            }

            ProgressView(value: progress)
                .tint(isStale ? palette.warning : palette.accent)

            HStack(alignment: .top, spacing: 8) {
                metric("Distance", value: Text(distanceText))
                metric("Duration", value: durationText(for: state))
                metric("Top speed", value: Text("\(topSpeed) \(speedUnit)"))
                metric("GPS", value: Text(gpsShortText(state.gpsFreshness)), valueColor: gpsColor)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        // Ohne containerBackground zeichnet WidgetKit im Dark Mode eine opake
        // schwarze Flaeche. Color.clear laesst das System-Liquid-Glass der
        // Lock-Screen-Karte durchscheinen (iOS 26).
        .containerBackground(for: .widget) {
            Color.clear
        }
        .background {
            // dezenter Lichtreflex, damit die Glasflaeche auch dann Kontur hat,
            // wenn das System keinen Blur beisteuert – bleibt voll transparent
            RadialGradient(
                colors: [palette.accent.opacity(0.16), .clear],
                center: .topLeading,
                startRadius: 2,
                endRadius: 260
            )
            .blendMode(.plusLighter)
            .allowsHitTesting(false)
        }
        .activityBackgroundTint(.clear)
        .activitySystemActionForegroundColor(.white)
        .widgetURL(URL(string: "velura://drive/active"))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Velura live drive. \(speedCaption) \(speed) \(speedUnit). Distance \(distanceText). Duration \(formattedDuration(state.elapsedSeconds)). Top speed \(topSpeed) \(speedUnit). \(gpsStatusText(state.gpsFreshness)). \(statusText)")
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "car.side.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.accent)
            Text("Velura")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.primary)

            Spacer(minLength: 8)

            Circle()
                .fill(statusColor)
                .frame(width: 6, height: 6)
            Text(statusText)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(statusColor)
        }
    }

    private func metric(_ title: String, value: Text, valueColor: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
            value
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DynamicIslandDriveActivityView {
    let context: ActivityViewContext<VeluraDriveActivityAttributes>

    private var state: VeluraDriveActivityAttributes.ContentState { context.state }
    private var isStale: Bool { context.isStale && !state.isEnded }
    private var palette: DrivePalette { DrivePalette() }
    private var speedUnit: String { state.usesMiles ? "mph" : "km/h" }
    private var distanceUnit: String { state.usesMiles ? "mi" : "km" }
    private var conversion: Double { state.usesMiles ? 0.621371 : 1 }
    private var speed: Int { Int((state.speedKmh * conversion).rounded()) }
    private var topSpeed: Int { Int((state.topSpeedKmh * conversion).rounded()) }
    private var distanceText: String { String(format: "%.1f %@", state.distanceKm * conversion, distanceUnit) }
    private var displayScale: CGFloat {
        switch state.displayScaleRawValue {
        case "compact": 0.92
        case "prominent": 1.08
        default: 1
        }
    }
    private var gpsColor: Color {
        gpsStatusColor(state.gpsFreshness, palette: palette)
    }

    var body: DynamicIsland {
        let palette = self.palette
        return DynamicIsland {
            DynamicIslandExpandedRegion(.leading) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(driveStatusText(isStale: isStale, isEnded: state.isEnded, isRunning: state.isRunning))
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(isStale ? palette.warning : Color.primary)
                    Text("Velura")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                .padding(.leading, 4)
            }
            DynamicIslandExpandedRegion(.trailing) {
                VStack(alignment: .trailing, spacing: 0) {
                    Text("\(speed)")
                        .font(.system(size: 26 * displayScale, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(isStale ? Color.secondary : Color.primary)
                    Text(speedUnit)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                .padding(.trailing, 4)
            }
            DynamicIslandExpandedRegion(.bottom) {
                HStack(alignment: .top, spacing: 8) {
                    islandMetric("Distance", value: Text(distanceText))
                    islandMetric("Duration", value: durationText(for: state))
                    islandMetric("Top speed", value: Text("\(topSpeed) \(speedUnit)"))
                    islandMetric("GPS", value: Text(gpsShortText(state.gpsFreshness)), valueColor: gpsColor)
                }
                .padding(.top, 4)
            }
        } compactLeading: {
            Image(systemName: "car.side.fill")
                .foregroundStyle(isStale ? palette.warning : palette.accent)
        } compactTrailing: {
            Text("\(speed)")
                .font(.system(size: 14 * displayScale, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(isStale ? palette.warning : Color.primary)
        } minimal: {
            Image(systemName: isStale ? "exclamationmark.triangle.fill" : "car.side.fill")
                .foregroundStyle(isStale ? palette.warning : palette.accent)
        }
        .keylineTint(isStale ? palette.warning : palette.accent)
        .widgetURL(URL(string: "velura://drive/active"))
    }

    private func islandMetric(_ title: String, value: Text, valueColor: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
            value
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct VeluraLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: VeluraDriveActivityAttributes.self) { context in
            LockScreenDriveActivityView(context: context)
        } dynamicIsland: { context in
            DynamicIslandDriveActivityView(context: context).body
        }
    }
}

@main
struct VeluraLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        VeluraLiveActivityWidget()
    }
}

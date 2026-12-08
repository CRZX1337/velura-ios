import SwiftUI

// The Drive tab. One hero instrument, one metric strip, one control cluster.
//
// Layer rule: the gauge and the metrics are content (opaque). Only the floating
// controls are glass, and they live in a single GlassEffectContainer so they
// sample once and morph as one body.
//
// Layout rule: the instrument never scrolls. Portrait stacks header → gauge →
// metrics → controls; landscape puts the gauge beside the readouts, which is
// also what keeps the floating tab bar off the metric card.

struct DriveView: View {
    @ObservedObject var model: SpeedometerModel
    @ObservedObject private var appearance = AppAppearance.shared

    @AppStorage("speedometer.usesMiles") private var usesMiles = false

    let rangeMaximum: Double
    let onResetRequested: () -> Void
    let onOpenActiveRoute: () -> Void
    let onOpenDriveMode: () -> Void
    let onOpenTest: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Namespace private var controlsNamespace
    @State private var showingFinishConfirmation = false

    private var unit: String { usesMiles ? "mph" : "km/h" }
    private var distanceUnit: String { usesMiles ? "mi" : "km" }
    private var conversion: Double { usesMiles ? 0.621371 : 1 }
    private var displayedSpeed: Double { model.displaySpeedKmh * conversion }
    private var displayedTopSpeed: Double { model.topSpeedKmh * conversion }
    private var displayedDistance: Double { model.distanceKm * conversion }

    private var speedIntensity: Double {
        guard rangeMaximum > 0 else { return 0 }
        return min(max(displayedSpeed / rangeMaximum, 0), 1)
    }

    private var gaugeStyle: VeluraGaugeStyle {
        switch appearance.dialStyle {
        case .minimal:
            .ring
        case .digitalHUD:
            .digital
        default:
            .arc
        }
    }

    private var motion: Animation {
        reduceMotion ? VeluraMotion.reduced : VeluraMotion.morph
    }

    private var isAccessibilitySize: Bool {
        dynamicTypeSize.isAccessibilitySize
    }

    var body: some View {
        GeometryReader { geometry in
            let isLandscape = geometry.size.width > geometry.size.height
            let inset = geometry.size.width < 380 ? CGFloat(16) : VeluraTheme.Spacing.gutter

            ZStack {
                VeluraAmbientBackdrop(
                    intensity: speedIntensity,
                    isWarning: model.isOverspeedWarningActive,
                    isActive: model.isSessionActive
                )

                if isLandscape {
                    landscapeContent(inset: inset)
                } else {
                    portraitContent(inset: inset)
                }
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: model.isSessionActive)
        .sensoryFeedback(.selection, trigger: model.hasUnfinishedSession)
        .alert("Finish this drive?", isPresented: $showingFinishConfirmation) {
            Button("Finish & save", role: .destructive) {
                withAnimation(motion) { model.finishSession() }
            }
            Button("Keep driving", role: .cancel) { }
        } message: {
            Text("The drive summary and route will be saved to your history.")
        }
    }

    // MARK: - Composition

    private func portraitContent(inset: CGFloat) -> some View {
        VStack(spacing: VeluraTheme.Spacing.tight + 4) {
            statusRow

            instrument
                .frame(maxHeight: .infinity)
                .layoutPriority(1)

            metricTimeline(axis: isAccessibilitySize ? .vertical : .horizontal)

            controls

            if !isAccessibilitySize {
                safetyNote
            }
        }
        .padding(.horizontal, inset)
        .padding(.top, VeluraTheme.Spacing.hairline)
        .padding(.bottom, VeluraTheme.Spacing.tight + 4)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func landscapeContent(inset: CGFloat) -> some View {
        HStack(spacing: VeluraTheme.Spacing.section) {
            instrument
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: VeluraTheme.Spacing.tight + 2) {
                statusRow
                metricTimeline(axis: .vertical)
                controls
            }
            .frame(maxWidth: 360)
        }
        .padding(.horizontal, inset + 4)
        .padding(.vertical, VeluraTheme.Spacing.tight)
        .frame(maxWidth: 980)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var instrument: some View {
        VeluraGauge(
            speed: displayedSpeed,
            maximum: rangeMaximum,
            unit: unit,
            style: gaugeStyle,
            isOverspeed: model.isOverspeedWarningActive
        )
        .padding(.vertical, 2)
    }

    // MARK: - Status

    private var statusRow: some View {
        HStack(spacing: 10) {
            statusCapsule
            Spacer(minLength: 8)
            if model.hasUnfinishedSession {
                Button(action: onResetRequested) {
                    Image(systemName: "arrow.counterclockwise")
                        .modifier(AdaptiveFont(size: 13, weight: .semibold))
                        .foregroundStyle(SpeedometerStyle.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .veluraGlassCircle(interactive: true)
                }
                .buttonStyle(VeluraGlassPressButtonStyle())
                .accessibilityLabel("Reset drive statistics")
                .accessibilityIdentifier("drive.reset")
                .transition(
                    VeluraMotion.transition(.scale(scale: 0.85).combined(with: .opacity), reduceMotion: reduceMotion)
                )
            }
        }
        .frame(minHeight: 44)
        .animation(motion, value: model.hasUnfinishedSession)
    }

    private var statusCapsule: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(gpsColor)
                .frame(width: 7, height: 7)

            Text(gpsLabel)
                .modifier(AdaptiveFont(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(SpeedometerStyle.foreground.opacity(0.92))
                .lineLimit(1)

            if model.isSessionActive && model.isGPSReadingReliable {
                Rectangle()
                    .fill(SpeedometerStyle.foreground.opacity(0.16))
                    .frame(width: 1, height: 12)
                Text("REC")
                    .modifier(AdaptiveFont(size: 11, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(SpeedometerStyle.warning)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .veluraContentCapsule()
        .animation(
            VeluraMotion.animation(VeluraMotion.stateChange, reduceMotion: reduceMotion),
            value: model.isGPSReadingReliable
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(model.gpsStatusTitle), \(model.gpsStatusDetail)")
    }

    private var gpsColor: Color {
        if model.isGPSReadingReliable { return SpeedometerStyle.mint }
        return model.isSessionActive ? .orange : SpeedometerStyle.secondary
    }

    private var gpsLabel: String {
        if model.isGPSReadingReliable {
            return "GPS ±\(Int(model.horizontalAccuracy.rounded())) m"
        }
        if model.isSessionActive { return "Locating…" }
        return "GPS ready"
    }

    // MARK: - Metrics

    private func metricTimeline(axis: Axis) -> some View {
        TimelineView(.animation(minimumInterval: 1, paused: !model.isSessionActive)) { context in
            metricStrip(axis: axis, now: context.date)
        }
    }

    @ViewBuilder
    private func metricStrip(axis: Axis, now: Date) -> some View {
        let values = metrics(at: now)

        if axis == .vertical {
            VStack(spacing: 10) {
                ForEach(values) { metric in
                    metricRow(metric, alignment: .leading)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .veluraContentCard(cornerRadius: VeluraTheme.Radius.card)
        } else {
            HStack(spacing: 0) {
                ForEach(Array(values.enumerated()), id: \.element.id) { index, value in
                    if index > 0 {
                        Rectangle()
                            .fill(SpeedometerStyle.foreground.opacity(0.18))
                            .frame(width: 1, height: 30)
                            .padding(.horizontal, 6)
                    }
                    metricRow(value, alignment: .leading)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 15)
            .veluraContentCard(cornerRadius: VeluraTheme.Radius.card)
        }
    }

    private struct MetricValue: Identifiable {
        let id: String
        let title: String
        let value: String
        let unit: String?
    }

    private func metrics(at date: Date) -> [MetricValue] {
        [
            MetricValue(
                id: "distance",
                title: "Distance",
                value: String(format: "%.1f", displayedDistance),
                unit: distanceUnit
            ),
            MetricValue(
                id: "top",
                title: "Top speed",
                value: "\(Int(displayedTopSpeed.rounded()))",
                unit: unit
            ),
            MetricValue(
                id: "duration",
                title: "Duration",
                value: durationText(model.elapsedTime(at: date)),
                unit: nil
            )
        ]
    }

    private func metricRow(_ metric: MetricValue, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 5) {
            Text(metric.title)
                .modifier(AdaptiveFont(size: 12, weight: .medium))
                .foregroundStyle(SpeedometerStyle.secondary)
                .lineLimit(1)

            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(metric.value)
                    .modifier(AdaptiveFont(size: 22, weight: .semibold).monospacedDigit())
                    .foregroundStyle(SpeedometerStyle.foreground)
                    .contentTransition(.numericText())
                    .animation(
                        VeluraMotion.animation(VeluraMotion.stateChange, reduceMotion: reduceMotion),
                        value: metric.value
                    )
                    .lineLimit(1)

                if let unit = metric.unit {
                    Text(unit)
                        .modifier(AdaptiveFont(size: 11, weight: .medium))
                        .foregroundStyle(SpeedometerStyle.secondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .center)
        .padding(.leading, alignment == .leading ? 8 : 0)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Controls

    private var controls: some View {
        GlassEffectContainer(spacing: 12) {
            VStack(spacing: 10) {
                primaryButton

                if isAccessibilitySize {
                    // Two capsules side by side truncate their labels at AX sizes.
                    VStack(spacing: 10) { secondaryRow }
                } else {
                    HStack(spacing: 10) { secondaryRow }
                }
            }
        }
        .animation(motion, value: model.isSessionActive)
        .animation(motion, value: model.hasUnfinishedSession)
    }

    /// Idle: the 0-100 test is one tap away, not buried in a menu. While a drive
    /// is running, Finish takes that slot and Drive Mode moves into More.
    @ViewBuilder
    private var secondaryRow: some View {
        if model.isSessionActive || model.hasUnfinishedSession {
            secondaryButton(
                title: model.isFinishingSession ? "Saving…" : "Finish",
                symbol: "flag.checkered",
                id: "finish",
                action: { showingFinishConfirmation = true }
            )
            .disabled(model.isFinishingSession)

            moreMenu
        } else {
            driveModeButton

            secondaryButton(
                title: "0–100",
                symbol: "stopwatch",
                id: "test",
                action: onOpenTest
            )
        }
    }

    private var driveModeButton: some View {
        secondaryButton(
            title: "Drive Mode",
            symbol: "steeringwheel",
            id: "drive-mode",
            action: onOpenDriveMode
        )
    }

    private var moreMenu: some View {
        Menu {
            Button(action: onOpenDriveMode) {
                Label("Drive Mode", systemImage: "steeringwheel")
            }
            .accessibilityIdentifier("drive.drive-mode")

            if model.isSessionActive || model.hasUnfinishedSession {
                Button {
                    onOpenActiveRoute()
                } label: {
                    Label("Live route", systemImage: "map")
                }
                .accessibilityIdentifier("drive.live-route")
            }

            if model.hasUnfinishedSession {
                Divider()
                Button(role: .destructive, action: onResetRequested) {
                    Label("Reset drive", systemImage: "arrow.counterclockwise")
                }
                .accessibilityIdentifier("drive.reset.menu")
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "ellipsis")
                    .modifier(AdaptiveFont(size: 13, weight: .semibold))
                Text("More")
                    .modifier(AdaptiveFont(size: 13, weight: .semibold))
            }
            .foregroundStyle(SpeedometerStyle.foreground)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 46)
            .contentShape(Capsule())
            .veluraGlassCapsule(tint: SpeedometerStyle.foreground.opacity(0.12), interactive: true)
            .glassEffectID("more", in: controlsNamespace)
        }
        .buttonStyle(VeluraGlassPressButtonStyle())
        .accessibilityIdentifier("drive.more")
    }

    private var primaryButton: some View {
        Button {
            withAnimation(motion) {
                if model.isSessionActive {
                    model.pauseSession()
                } else {
                    model.startSession()
                }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: primarySymbol)
                    .modifier(AdaptiveFont(size: 17, weight: .bold))
                    .contentTransition(.symbolEffect(.replace))

                Text(primaryTitle)
                    .modifier(AdaptiveFont(size: 17, weight: .semibold))
                    .contentTransition(.opacity)
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 58)
        }
        .buttonStyle(.glassProminent)
        .tint(SpeedometerStyle.deepAccent)
        .disabled(model.isDriveStorageLoading || model.isFinishingSession)
        .accessibilityIdentifier("drive.primaryAction")
        .accessibilityHint(model.isSessionActive ? "Pauses GPS tracking and drive statistics" : "Starts or resumes GPS speed and trip tracking")
    }

    private func secondaryButton(
        title: String,
        symbol: String,
        id: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .modifier(AdaptiveFont(size: 13, weight: .semibold))
                Text(title)
                    .modifier(AdaptiveFont(size: 13, weight: .semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(SpeedometerStyle.foreground)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 46)
            .contentShape(Capsule())
            .veluraGlassCapsule(tint: SpeedometerStyle.foreground.opacity(0.12), interactive: true)
            .glassEffectID(id, in: controlsNamespace)
        }
        .buttonStyle(VeluraGlassPressButtonStyle())
        .accessibilityIdentifier("drive." + id)
    }

    private var primaryTitle: String {
        if model.isDriveStorageLoading { return "Restoring drive" }
        if model.isFinishingSession { return "Saving drive" }
        if model.isSessionActive { return "Pause" }
        if model.hasUnfinishedSession { return "Resume" }
        return "Start drive"
    }

    private var primarySymbol: String {
        if model.isSessionActive { return "pause.fill" }
        return "play.fill"
    }

    private var safetyNote: some View {
        Text("GPS speed is an estimate. Drive safely.")
            .modifier(AdaptiveFont(size: 12, weight: .medium))
            .foregroundStyle(SpeedometerStyle.secondary)
            .multilineTextAlignment(.center)
            .padding(.top, 2)
    }

    private func durationText(_ duration: TimeInterval) -> String {
        let total = max(0, Int(duration))
        if total < 3600 {
            return String(format: "%d:%02d", total / 60, total % 60)
        }
        return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}

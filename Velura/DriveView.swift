import SwiftUI

// The Drive tab. One hero instrument, one metric strip, one control cluster.
//
// Layer rule: the gauge and the metrics are content (opaque). Only the floating
// controls are glass, and they live in a single GlassEffectContainer so they
// sample once and morph as one body.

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

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 720
            let gaugeHeight = min(max(geometry.size.height * (compact ? 0.34 : 0.38), 220), 330)

            ZStack {
                VeluraAmbientBackdrop(
                    intensity: speedIntensity,
                    isWarning: model.isOverspeedWarningActive,
                    isActive: model.isSessionActive
                )

                ScrollView(showsIndicators: false) {
                    VStack(spacing: compact ? 14 : 18) {
                        statusRow
                        VeluraGauge(
                            speed: displayedSpeed,
                            maximum: rangeMaximum,
                            unit: unit,
                            style: gaugeStyle,
                            isOverspeed: model.isOverspeedWarningActive
                        )
                        .frame(height: gaugeHeight)
                        .padding(.vertical, 2)

                        metrics
                        controls
                        safetyNote
                    }
                    .padding(.horizontal, geometry.size.width < 380 ? 16 : 20)
                    .padding(.top, 6)
                    // Landscape floats the tab bar over the content; reserve it.
                    .padding(.bottom, compact ? 96 : 28)
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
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

    // MARK: - Status

    private var statusRow: some View {
        HStack(spacing: 10) {
            statusCapsule
            Spacer(minLength: 8)
            if model.hasUnfinishedSession {
                Button(action: onResetRequested) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SpeedometerStyle.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .veluraGlassCircle(interactive: true)
                }
                .buttonStyle(VeluraGlassPressButtonStyle())
                .accessibilityLabel("Reset drive statistics")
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
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(SpeedometerStyle.foreground.opacity(0.92))
                .lineLimit(1)

            if model.isSessionActive && model.isGPSReadingReliable {
                Rectangle()
                    .fill(SpeedometerStyle.foreground.opacity(0.16))
                    .frame(width: 1, height: 12)
                Text("REC")
                    .font(.system(size: 11, weight: .bold))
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

    private var metrics: some View {
        TimelineView(.animation(minimumInterval: 1, paused: !model.isSessionActive)) { context in
            HStack(spacing: 0) {
                metric("Distance", value: String(format: "%.1f", displayedDistance), unit: distanceUnit)
                metricDivider
                metric("Top speed", value: "\(Int(displayedTopSpeed.rounded()))", unit: unit)
                metricDivider
                metric("Duration", value: durationText(model.elapsedTime(at: context.date)), unit: nil)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 15)
            .veluraContentCard(cornerRadius: VeluraTheme.Radius.card)
        }
    }

    private var metricDivider: some View {
        Rectangle()
            .fill(SpeedometerStyle.foreground.opacity(0.18))
            .frame(width: 1, height: 30)
            .padding(.horizontal, 6)
    }

    private func metric(_ title: String, value: String, unit: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(SpeedometerStyle.secondary)
                .lineLimit(1)

            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 22, weight: .semibold).monospacedDigit())
                    .foregroundStyle(SpeedometerStyle.foreground)
                    .contentTransition(.numericText())
                    .animation(
                        VeluraMotion.animation(VeluraMotion.stateChange, reduceMotion: reduceMotion),
                        value: value
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)

                if let unit {
                    Text(unit)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(SpeedometerStyle.secondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 8)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Controls

    private var controls: some View {
        GlassEffectContainer(spacing: 12) {
            VStack(spacing: 10) {
                primaryButton

                HStack(spacing: 10) {
                    secondaryButton(
                        title: "Drive Mode",
                        symbol: "steeringwheel",
                        id: "drive-mode",
                        action: onOpenDriveMode
                    )

                    if model.isSessionActive || model.hasUnfinishedSession {
                        secondaryButton(
                            title: "Route",
                            symbol: "map",
                            id: "live-route",
                            action: onOpenActiveRoute
                        )
                        .transition(secondaryButtonTransition)
                        secondaryButton(
                            title: model.isFinishingSession ? "Saving…" : "Finish",
                            symbol: "flag.checkered",
                            id: "finish",
                            action: { showingFinishConfirmation = true }
                        )
                        .disabled(model.isFinishingSession)
                        .transition(secondaryButtonTransition)
                    } else {
                        secondaryButton(
                            title: "0–100",
                            symbol: "stopwatch",
                            id: "test",
                            action: onOpenTest
                        )
                        .transition(secondaryButtonTransition)
                    }
                }
            }
        }
        .animation(motion, value: model.isSessionActive)
        .animation(motion, value: model.hasUnfinishedSession)
    }

    private var secondaryButtonTransition: AnyTransition {
        VeluraMotion.transition(
            .opacity.combined(with: .scale(scale: 0.94)),
            reduceMotion: reduceMotion
        )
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
                    .font(.system(size: 17, weight: .bold))
                    .contentTransition(.symbolEffect(.replace))

                Text(primaryTitle)
                    .font(.system(size: 17, weight: .semibold))
                    .contentTransition(.opacity)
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
                    .font(.system(size: 13, weight: .semibold))
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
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
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(SpeedometerStyle.secondary)
            .multilineTextAlignment(.center)
            .padding(.top, 6)
    }

    private func durationText(_ duration: TimeInterval) -> String {
        let total = max(0, Int(duration))
        if total < 3600 {
            return String(format: "%d:%02d", total / 60, total % 60)
        }
        return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}

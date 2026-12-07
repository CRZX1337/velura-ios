import CoreLocation
import SwiftUI
import UIKit

// Two steps, one decision each: what Velura is, then location access.
// No feature-card wall, no custom glass chrome — the only controls are the
// system glass button styles.

struct FirstLaunchSetupView: View {
    @ObservedObject var model: SpeedometerModel
    let onContinue: () -> Void

    @ObservedObject private var appearance = AppAppearance.shared
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var step = 0
    @State private var hasAppeared = false

    private var isLocationAuthorized: Bool {
        model.authorizationStatus == .authorizedAlways || model.authorizationStatus == .authorizedWhenInUse
    }

    private var needsSettings: Bool {
        model.authorizationStatus == .denied || model.authorizationStatus == .restricted
    }

    private var motion: Animation {
        reduceMotion ? VeluraMotion.reduced : VeluraMotion.morph
    }

    var body: some View {
        ZStack {
            VeluraAmbientBackdrop(
                intensity: 0.2,
                isWarning: needsSettings,
                isActive: isLocationAuthorized
            )

            VStack(spacing: 0) {
                GeometryReader { proxy in
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 0) {
                        brandMark
                            .padding(.top, 10)

                        Group {
                            if step == 0 {
                                welcome
                                    .transition(stepTransition(insertionEdge: .leading))
                            } else {
                                location
                                    .transition(stepTransition(insertionEdge: .trailing))
                            }
                        }
                            .padding(.top, 28)
                            .frame(maxWidth: 520)
                        }
                        .padding(.horizontal, 24)
                        .frame(maxWidth: 560)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: proxy.size.height, alignment: .top)
                    }
                }

                footer
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
                    .padding(.bottom, 18)
            }
            .opacity(hasAppeared ? 1 : 0)
            .offset(y: hasAppeared || reduceMotion ? 0 : 12)
            .animation(VeluraMotion.animation(VeluraMotion.content, reduceMotion: reduceMotion), value: hasAppeared)
        }
        .preferredColorScheme(appearance.preferredColorScheme)
        .onAppear {
            model.refreshLocationAuthorizationStatus()
            withAnimation(VeluraMotion.animation(VeluraMotion.content, reduceMotion: reduceMotion)) {
                hasAppeared = true
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.refreshLocationAuthorizationStatus()
            }
        }
    }

    // MARK: - Brand

    private var brandMark: some View {
        VStack(spacing: 8) {
            Image(systemName: "gauge.with.dots.needle.67percent")
                .modifier(AdaptiveFont(size: 30, weight: .medium))
                .foregroundStyle(SpeedometerStyle.accent)
                .symbolRenderingMode(.hierarchical)
                .accessibilityHidden(true)

            Text("VELURA")
                .modifier(AdaptiveFont(size: 12, weight: .semibold))
                .tracking(5)
                .foregroundStyle(SpeedometerStyle.foreground.opacity(0.85))
                .padding(.leading, 5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Velura")
    }

    // MARK: - Step 1

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Know your drive.")
                .modifier(AdaptiveFont(size: 40, weight: .bold))
                .tracking(-1.2)
                .foregroundStyle(SpeedometerStyle.foreground)
                .fixedSize(horizontal: false, vertical: true)

            Text("Live speed, saved routes and a cockpit built for the road — measured from GPS, stored on this iPhone.")
                .modifier(AdaptiveFont(size: 17, weight: .regular))
                .foregroundStyle(SpeedometerStyle.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 7) {
                Image(systemName: "lock.fill")
                    .modifier(AdaptiveFont(size: 12, weight: .semibold))
                Text("Your drives stay on this iPhone.")
                    .modifier(AdaptiveFont(size: 13, weight: .medium))
            }
            .foregroundStyle(SpeedometerStyle.secondary.opacity(0.95))

            HStack(spacing: 18) {
                fact("speedometer", "Speed")
                fact("map", "Routes")
                fact("chart.line.uptrend.xyaxis", "Insights")
            }
            .padding(.top, 2)

            VeluraGauge(
                speed: 48,
                maximum: 100,
                unit: "km/h",
                style: .arc,
                isOverspeed: false
            )
            .frame(height: 210)
            .padding(.vertical, 4)
            .accessibilityHidden(true)

            Button {
                advance()
            } label: {
                Text("Continue")
                    .modifier(AdaptiveFont(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 54)
            }
            .buttonStyle(.glassProminent)
            .tint(SpeedometerStyle.deepAccent)
            .accessibilityIdentifier("onboarding.continue")
            .padding(.top, 6)

        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fact(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .modifier(AdaptiveFont(size: 15, weight: .semibold))
                .foregroundStyle(SpeedometerStyle.accent)
            Text(title)
                .modifier(AdaptiveFont(size: 14, weight: .medium))
                .foregroundStyle(SpeedometerStyle.secondary.opacity(0.95))
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Step 2

    private var location: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: needsSettings ? "location.slash" : "location.circle")
                .modifier(AdaptiveFont(size: 46, weight: .light))
                .foregroundStyle(needsSettings ? SpeedometerStyle.warning : SpeedometerStyle.accent)
                .symbolRenderingMode(.hierarchical)
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)

            Text("Location, only while driving.")
                .modifier(AdaptiveFont(size: 32, weight: .bold))
                .tracking(-0.8)
                .foregroundStyle(SpeedometerStyle.foreground)
                .fixedSize(horizontal: false, vertical: true)

            Text(locationDetail)
                .modifier(AdaptiveFont(size: 16, weight: .regular))
                .foregroundStyle(SpeedometerStyle.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 10) {
                Button(action: handlePrimaryAction) {
                    Text(primaryTitle)
                        .modifier(AdaptiveFont(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 54)
                }
                .buttonStyle(.glassProminent)
                .tint(SpeedometerStyle.deepAccent)
                .accessibilityIdentifier("onboarding.continue")
                .accessibilityHint(primaryHint)

                if !isLocationAuthorized {
                    Button(action: onContinue) {
                        Text("Not now")
                            .modifier(AdaptiveFont(size: 16, weight: .medium))
                            .foregroundStyle(SpeedometerStyle.foreground.opacity(0.92))
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 48)
                    }
                    .buttonStyle(.glass)
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(VeluraMotion.animation(VeluraMotion.stateChange, reduceMotion: reduceMotion), value: model.authorizationStatus)
    }

    private var locationDetail: String {
        switch model.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            "Location is on. Velura measures speed and distance only while a drive is active."
        case .denied:
            "Location is off. Open Settings to allow it, or continue without live speed and route recording."
        case .restricted:
            "Location is restricted on this device. You can still continue without it."
        case .notDetermined:
            "Velura uses your location to measure speed and distance. It is only read while a drive is active and never leaves this iPhone."
        @unknown default:
            "You can continue without location and change access later in Settings."
        }
    }

    private var primaryTitle: String {
        if isLocationAuthorized { return "Continue" }
        if needsSettings { return "Open Settings" }
        return "Enable location"
    }

    private var primaryHint: String {
        if isLocationAuthorized { return "Continues to Velura" }
        if needsSettings { return "Opens iOS Settings to change location access" }
        return "Requests location access while a drive is active"
    }

    private func handlePrimaryAction() {
        if isLocationAuthorized {
            onContinue()
        } else if needsSettings {
            guard let settingsURL = URL(string: UIApplication.openSettingsURLString) else { return }
            openURL(settingsURL)
        } else {
            model.requestLocationAuthorization()
        }
    }

    private func stepTransition(insertionEdge: Edge) -> AnyTransition {
        VeluraMotion.transition(.asymmetric(
            insertion: .move(edge: insertionEdge).combined(with: .opacity),
            removal: .move(edge: insertionEdge).combined(with: .opacity)
        ), reduceMotion: reduceMotion)
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(0..<2, id: \.self) { index in
                    Capsule()
                        .fill(index == step ? SpeedometerStyle.accent : SpeedometerStyle.foreground.opacity(0.18))
                        .frame(width: index == step ? 18 : 6, height: 6)
                }
            }
            .animation(motion, value: step)
            .accessibilityHidden(true)
        }
    }

    private func advance() {
        withAnimation(motion) {
            step = 1
        }
    }
}

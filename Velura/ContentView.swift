import SwiftUI
import UIKit

private enum MainTab: Hashable {
    case drive
    case history
    case settings
}

struct ContentView: View {
    @ObservedObject private var appearance = AppAppearance.shared
    @StateObject private var model = SpeedometerModel()
    @StateObject private var driveHistoryStore = DriveHistoryStore.shared
    // Kept on the shell, not on the cover: closing Drive Mode used to destroy a
    // running in-app route and its media session.
    @StateObject private var driveModeMedia = DriveMediaController()
    @StateObject private var driveModeNavigation = InAppNavigationController()
    @AppStorage("speedometer.selectedRange") private var selectedRange = 100
    @AppStorage("speedometer.customRange") private var customRange = 160
    @AppStorage("speedometer.usesMiles") private var usesMiles = false
    @AppStorage("speedometer.dashboard.displayScale") private var dashboardDisplayScaleRawValue = DashboardDisplayScale.standard.rawValue
    @AppStorage("speedometer.keepScreenAwake") private var keepScreenAwake = true
    @AppStorage("speedometer.overspeed.enabled") private var overspeedWarningEnabled = false
    @AppStorage("speedometer.overspeed.thresholdKmh") private var overspeedThresholdKmh = 100.0
    @AppStorage("speedometer.firstLaunchSetup.completed") private var hasCompletedFirstLaunchSetup = false
    @State private var showingResetConfirmation = false
    @State private var showsActiveDriveMap = false
    @State private var showsDriveMode = false
    @State private var showsAccelerationTest = false
    @State private var pendingActiveDriveMapRequest = false
    @State private var selectedTab: MainTab = .drive
    @Namespace private var rangeSelectionNamespace
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var unit: String { usesMiles ? "mph" : "km/h" }
    private var unitConversion: Double { usesMiles ? 0.621371 : 1 }
    private var displayedSpeed: Double { usesMiles ? model.displaySpeedKmh * 0.621371 : model.displaySpeedKmh }
    private func displayedSpeed(for speedKmh: Double) -> Double { speedKmh * unitConversion }
    private var rangeMaximum: Double { Double(selectedRange == -1 ? customRange : selectedRange) }
    private var displayedWarningThreshold: Double { usesMiles ? overspeedThresholdKmh * 0.621371 : overspeedThresholdKmh }
    private var gaugePreviewProgress: Double {
        guard rangeMaximum > 0 else { return 0 }
        return min(max(displayedSpeed / rangeMaximum, 0), 1)
    }
    private var warningThresholdRange: ClosedRange<Double> {
        let conversion = usesMiles ? 0.621371 : 1.0
        return (20.0 * conversion)...(240.0 * conversion)
    }

    private var isSetupComplete: Bool {
        hasCompletedFirstLaunchSetup || ProcessInfo.processInfo.arguments.contains("-uiTesting")
    }

    var body: some View {
        Group {
            if isSetupComplete {
                mainTabInterface
                    .transition(
                        VeluraMotion.transition(.opacity.combined(with: .move(edge: .trailing)), reduceMotion: reduceMotion)
                    )
            } else {
                FirstLaunchSetupView(model: model, onContinue: completeFirstLaunchSetup)
                    .transition(
                        VeluraMotion.transition(.opacity.combined(with: .move(edge: .leading)), reduceMotion: reduceMotion)
                    )
            }
        }
        .animation(VeluraMotion.animation(VeluraMotion.tabChange, reduceMotion: reduceMotion), value: hasCompletedFirstLaunchSetup)
        .onOpenURL { url in
            guard url.scheme == "velura", url.host == "drive", url.path == "/active" else { return }
            selectedTab = .drive
            if model.isDriveStorageLoading {
                pendingActiveDriveMapRequest = true
            } else {
                showsActiveDriveMap = model.hasUnfinishedSession
            }
        }
        .onChange(of: model.isDriveStorageLoading) { _, isLoading in
            guard !isLoading, pendingActiveDriveMapRequest else { return }
            pendingActiveDriveMapRequest = false
            showsActiveDriveMap = model.hasUnfinishedSession
        }
        .fullScreenCover(isPresented: $showsActiveDriveMap) {
            ActiveDriveView(model: model) {
                showsActiveDriveMap = false
            }
        }
        .fullScreenCover(isPresented: $showsDriveMode) {
            DriveModeView(
                model: model,
                media: driveModeMedia,
                navigation: driveModeNavigation
            ) {
                showsDriveMode = false
            }
        }
        .alert("Drive storage issue", isPresented: Binding(
            get: { model.drivePersistenceErrorMessage != nil || driveHistoryStore.persistenceErrorMessage != nil },
            set: { isPresented in
                guard !isPresented else { return }
                model.dismissDrivePersistenceError()
                driveHistoryStore.dismissPersistenceError()
            }
        )) {
            Button("OK", role: .cancel) {
                model.dismissDrivePersistenceError()
                driveHistoryStore.dismissPersistenceError()
            }
        } message: {
            Text(model.drivePersistenceErrorMessage ?? driveHistoryStore.persistenceErrorMessage ?? "Drive data could not be saved.")
        }
    }

    private func completeFirstLaunchSetup() {
        hasCompletedFirstLaunchSetup = true
    }

    private var speedWarningIcon: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .modifier(AdaptiveFont(size: 17, weight: .semibold))
            .foregroundStyle(SpeedometerStyle.warning)
            .symbolEffect(.pulse, options: .repeating, isActive: model.isOverspeedWarningActive && !reduceMotion)
    }

    private var speedWarningDetails: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("SPEED WARNING")
                .modifier(AdaptiveFont(size: 11, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(SpeedometerStyle.warning)
            Text("Limit \(Int(displayedWarningThreshold.rounded())) \(unit)")
                .modifier(AdaptiveFont(size: 11, weight: .medium))
                .foregroundStyle(SpeedometerStyle.foreground.opacity(0.86))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var speedWarningValue: some View {
        Text("\(Int(displayedSpeed.rounded())) \(unit)")
            .modifier(AdaptiveFont(size: 18, weight: .semibold).monospacedDigit())
            .foregroundStyle(SpeedometerStyle.foreground)
            .contentTransition(.numericText())
            .fixedSize(horizontal: false, vertical: true)
    }

    private var mainTabInterface: some View {
        TabView(selection: $selectedTab) {
            Tab("Drive", systemImage: "speedometer", value: MainTab.drive) {
                driveScreen
            }

            Tab("Drives", systemImage: "clock.arrow.circlepath", value: MainTab.history) {
                NavigationStack {
                    DriveHistoryView()
                }
            }

            Tab("Settings", systemImage: "slider.horizontal.3", value: MainTab.settings) {
                NavigationStack {
                    SettingsScreen(model: model)
                }
            }
        }
        .tint(SpeedometerStyle.accent)
        .toolbarVisibility(.visible, for: .tabBar)
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: selectedTab != .drive && (model.isSessionActive || model.hasUnfinishedSession)) {
            ActiveDriveAccessory(model: model) {
                selectedTab = .drive
                showsDriveMode = true
            }
        }
        .animation(VeluraMotion.animation(VeluraMotion.tabChange, reduceMotion: reduceMotion), value: selectedTab)
        .animation(
            VeluraMotion.animation(VeluraMotion.content, reduceMotion: reduceMotion),
            value: model.isSessionActive || model.hasUnfinishedSession
        )
        .preferredColorScheme(appearance.preferredColorScheme)
        .safeAreaInset(edge: .top, spacing: 0) {
            if model.isOverspeedWarningActive {
                speedWarningBanner
                    .padding(.horizontal, 22)
                    .padding(.top, 8)
                    .padding(.bottom, 6)
                    .transition(VeluraMotion.transition(.move(edge: .top).combined(with: .opacity), reduceMotion: reduceMotion))
            }
        }
        .animation(VeluraMotion.animation(VeluraMotion.stateChange, reduceMotion: reduceMotion), value: model.isOverspeedWarningActive)
        .sensoryFeedback(.selection, trigger: selectedTab)
        .onAppear {
            syncOverspeedWarning()
            model.configureKeepScreenAwake(keepScreenAwake)
        }
        .onChange(of: keepScreenAwake) { _, enabled in
            model.configureKeepScreenAwake(enabled)
        }
        .onChange(of: usesMiles) { _, _ in model.refreshLiveActivity() }
        .onChange(of: appearance.theme) { _, _ in model.refreshLiveActivity() }
        .onChange(of: appearance.appearanceMode) { _, _ in model.refreshLiveActivity() }
        .onChange(of: appearance.dialStyle) { _, _ in model.refreshLiveActivity() }
        .onChange(of: dashboardDisplayScaleRawValue) { _, _ in model.refreshLiveActivity() }
        .onChange(of: selectedRange) { _, _ in model.refreshLiveActivity() }
        .onChange(of: customRange) { _, _ in model.refreshLiveActivity() }
        .onChange(of: overspeedWarningEnabled) { _, _ in syncOverspeedWarning() }
        .onChange(of: overspeedThresholdKmh) { _, _ in syncOverspeedWarning() }
        .alert("Location access is off", isPresented: $model.showLocationAlert) {
            Button("Open Settings") {
                if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                    openURL(settingsURL)
                }
            }
            Button("Not now", role: .cancel) { }
        } message: {
            Text(model.hasUnfinishedSession
                ? "Allow location access in Settings to resume this drive. You can still end it and save the recorded portion without location."
                : "Allow location access in Settings to measure your live speed and trip distance.")
        }
        .confirmationDialog("Unfinished drive found", isPresented: $model.showDriveRecoveryChoice, titleVisibility: .visible) {
            Button("Resume drive") {
                model.resumeRecoveredDrive()
            }
            Button("End and save recorded portion", role: .destructive) {
                model.finishSession()
            }
            Button("Not now", role: .cancel) { }
        } message: {
            Text(model.driveRecoveryMessage)
        }
    }

    private func syncOverspeedWarning() {
        model.configureOverspeedWarning(enabled: overspeedWarningEnabled, thresholdKmh: overspeedThresholdKmh)
    }

    @ViewBuilder
    private var speedWarningBanner: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        speedWarningIcon
                        speedWarningDetails
                    }
                    speedWarningValue
                }
            } else {
                HStack(spacing: 11) {
                    speedWarningIcon
                    speedWarningDetails
                    Spacer(minLength: 8)
                    speedWarningValue
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .veluraGlassCard(
            cornerRadius: VeluraTheme.Radius.card,
            tint: SpeedometerStyle.warning.opacity(0.22)
        )
        .accessibilityElement(children: .combine)
    }

    private var driveScreen: some View {
        DriveView(
            model: model,
            rangeMaximum: rangeMaximum,
            onResetRequested: { showingResetConfirmation = true },
            onOpenActiveRoute: { showsActiveDriveMap = true },
            onOpenDriveMode: { showsDriveMode = true },
            onOpenTest: { showsAccelerationTest = true }
        )
        .confirmationDialog("Reset this drive?", isPresented: $showingResetConfirmation, titleVisibility: .visible) {
            Button("Reset drive", role: .destructive) {
                withAnimation(VeluraMotion.animation(VeluraMotion.selection, reduceMotion: reduceMotion)) { model.resetSession() }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Your top speed, distance and drive time will be cleared.")
        }
        .sheet(isPresented: $showsAccelerationTest) {
            NavigationStack {
                AccelerationTestView(model: model)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { showsAccelerationTest = false }
                        }
                    }
            }
        }
    }

}

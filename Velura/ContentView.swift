import SwiftUI
import UIKit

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

private enum MainTab: Hashable {
    case drive
    case history
    case settings
}

struct ContentView: View {
    @ObservedObject private var appearance = AppAppearance.shared
    @StateObject private var model = SpeedometerModel()
    @StateObject private var driveHistoryStore = DriveHistoryStore.shared
    @AppStorage("speedometer.selectedRange") private var selectedRange = 100
    @AppStorage("speedometer.customRange") private var customRange = 160
    @AppStorage("speedometer.usesMiles") private var usesMiles = false
    @AppStorage("speedometer.dashboard.displayScale") private var dashboardDisplayScaleRawValue = DashboardDisplayScale.standard.rawValue
    @AppStorage("speedometer.showsGPSStatus") private var showsGPSStatus = true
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
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .trailing)))
            } else {
                FirstLaunchSetupView(model: model, onContinue: completeFirstLaunchSetup)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .leading)))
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
            DriveModeView(model: model) {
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
                .modifier(AdaptiveFont(size: 10, weight: .bold, design: .rounded))
                .tracking(1.1)
                .foregroundStyle(SpeedometerStyle.warning)
            Text("Limit \(Int(displayedWarningThreshold.rounded())) \(unit)")
                .modifier(AdaptiveFont(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(SpeedometerStyle.foreground.opacity(0.86))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var speedWarningValue: some View {
        Text("\(Int(displayedSpeed.rounded())) \(unit)")
            .modifier(AdaptiveFont(size: 18, weight: .semibold, design: .rounded).monospacedDigit())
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
                    settingsScreen
                }
            }
        }
        .tint(SpeedometerStyle.accent)
        .toolbarVisibility(.visible, for: .tabBar)
        .tabBarMinimizeBehavior(.onScrollDown)
        .animation(VeluraMotion.animation(VeluraMotion.tabChange, reduceMotion: reduceMotion), value: selectedTab)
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
            cornerRadius: 18,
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

    private var settingsScreen: some View {
        Form {
            Section("Drive") {
                Picker("Units", selection: $usesMiles) {
                    Text("km/h").tag(false)
                    Text("mph").tag(true)
                }
                .pickerStyle(.segmented)

                Toggle("Keep screen awake", isOn: $keepScreenAwake)
                Toggle("Speed warning", isOn: $overspeedWarningEnabled)

                if overspeedWarningEnabled {
                    warningThresholdRow
                }
            }

            Section("Display") {
                Toggle("Show GPS status", isOn: $showsGPSStatus)

                NavigationLink {
                    rangeSettingsPage
                } label: {
                    LabeledContent("Dial range", value: "0–\(Int(displayedRangeMaximum.rounded())) \(unit)")
                }

                NavigationLink {
                    appearanceSettingsPage
                } label: {
                    LabeledContent(
                        "Appearance",
                        value: "\(appearance.theme.title) · \(appearance.dialStyle.curatedTitle)"
                    )
                }
            }

            Section {
                LabeledContent("Version", value: appVersion)
            } header: {
                Text("About")
            } footer: {
                Text("GPS status shows signal accuracy on the Drive screen. Speed is estimated from GPS.")
                    .foregroundStyle(SpeedometerStyle.secondary.opacity(0.9))
            }
        }
        .scrollContentBackground(.hidden)
        .background {
            VeluraAmbientBackdrop(intensity: 0.14, isWarning: false, isActive: model.isSessionActive)
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.large)
        .toolbarVisibility(.visible, for: .tabBar)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .sensoryFeedback(.selection, trigger: appearance.theme)
        .sensoryFeedback(.selection, trigger: appearance.dialStyle)
        .sensoryFeedback(.selection, trigger: selectedRange)
    }

    private var warningThresholdRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Warning at")
                Spacer()
                Text("\(Int(displayedWarningThreshold.rounded())) \(unit)")
                    .foregroundStyle(SpeedometerStyle.secondary)
                    .monospacedDigit()
            }

            Slider(
                value: Binding(
                    get: { displayedWarningThreshold },
                    set: { overspeedThresholdKmh = usesMiles ? $0 / 0.621371 : $0 }
                ),
                in: warningThresholdRange,
                step: usesMiles ? 5.0 * 0.621371 : 5.0
            )
            .tint(SpeedometerStyle.warning)
            .accessibilityLabel("Overspeed warning threshold in \(unit)")
        }
        .padding(.vertical, 2)
    }

    private var rangeSettingsPage: some View {
        ScrollView(showsIndicators: false) {
            rangePicker
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
        }
        .background {
            VeluraAmbientBackdrop(intensity: 0.12)
        }
        .navigationTitle("Dial range")
        .navigationBarTitleDisplayMode(.inline)
        .scrollEdgeEffectStyle(.soft, for: .top)
    }

    private var appearanceSettingsPage: some View {
        ScrollView(showsIndicators: false) {
            appearanceSection
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
        }
        .background {
            VeluraAmbientBackdrop(intensity: 0.12)
        }
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
        .scrollEdgeEffectStyle(.soft, for: .top)
    }

    private var displayedRangeMaximum: Double {
        usesMiles ? rangeMaximum * 0.621371 : rangeMaximum
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }

    private var keepScreenAwakeSetting: some View {
        Toggle(isOn: $keepScreenAwake) {
            HStack(spacing: 10) {
                Image(systemName: "sun.max.fill")
                    .modifier(AdaptiveFont(size: 15, weight: .semibold))
                    .foregroundStyle(SpeedometerStyle.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Keep screen awake")
                        .modifier(AdaptiveFont(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(SpeedometerStyle.foreground)
                    Text("Prevent auto-lock during an active drive")
                        .modifier(AdaptiveFont(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(SpeedometerStyle.secondary)
                }
            }
        }
        .tint(SpeedometerStyle.accent)
        .padding(15)
        .veluraContentCard(cornerRadius: 21)
        .accessibilityLabel("Keep screen awake during active drives")
    }

    private var dashboardDisplayScaleSetting: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .modifier(AdaptiveFont(size: 15, weight: .semibold))
                    .foregroundStyle(SpeedometerStyle.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Dashboard display")
                        .modifier(AdaptiveFont(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(SpeedometerStyle.foreground)
                    Text("Scale the gauge and speed readout")
                        .modifier(AdaptiveFont(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(SpeedometerStyle.secondary)
                }
            }

            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    Picker("Dashboard scale", selection: $dashboardDisplayScaleRawValue) {
                        ForEach(DashboardDisplayScale.allCases) { scale in
                            Text(scale.title).tag(scale.rawValue)
                        }
                    }
                    .pickerStyle(.menu)
                } else {
                    Picker("Dashboard scale", selection: $dashboardDisplayScaleRawValue) {
                        ForEach(DashboardDisplayScale.allCases) { scale in
                            Text(scale.title).tag(scale.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
            .accessibilityLabel("Dashboard display scale")

            Text("Controls and trip metrics stay full size.")
                .modifier(AdaptiveFont(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(SpeedometerStyle.secondary)
        }
        .padding(15)
        .veluraContentCard(cornerRadius: 21)
    }

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 10) {
                Image(systemName: "paintpalette.fill")
                    .modifier(AdaptiveFont(size: 15, weight: .semibold))
                    .foregroundStyle(SpeedometerStyle.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Appearance")
                        .modifier(AdaptiveFont(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(SpeedometerStyle.foreground)
                    Text("Choose an appearance and dial style")
                        .modifier(AdaptiveFont(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(SpeedometerStyle.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 9) {
                Text("APPEARANCE MODE")
                    .modifier(AdaptiveFont(size: 9, weight: .bold, design: .rounded))
                    .tracking(1.1)
                    .foregroundStyle(SpeedometerStyle.secondary)
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        Picker("Appearance mode", selection: $appearance.appearanceMode) {
                            ForEach(AppAppearanceMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.menu)
                    } else {
                        Picker("Appearance mode", selection: $appearance.appearanceMode) {
                            ForEach(AppAppearanceMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }
                .accessibilityLabel("Appearance mode")
                Text(appearance.appearanceMode == .palette
                     ? "Using the \(appearance.theme.title) palette."
                     : "Using the \(appearance.appearanceMode.title.lowercased()) appearance.")
                    .modifier(AdaptiveFont(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(SpeedometerStyle.secondary)
            }

            VStack(alignment: .leading, spacing: 9) {
                Text("CURATED PALETTE")
                    .modifier(AdaptiveFont(size: 9, weight: .bold, design: .rounded))
                    .tracking(1.1)
                    .foregroundStyle(SpeedometerStyle.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 190 : 92), spacing: 8)], spacing: 8) {
                    ForEach(AppearanceTheme.allCases) { theme in
                        themeOption(theme)
                    }
                }
            }

            Rectangle()
                .fill(SpeedometerStyle.foreground.opacity(0.1))
                .frame(height: 1)

            VStack(alignment: .leading, spacing: 9) {
                Text("SPEEDOMETER DIAL")
                    .modifier(AdaptiveFont(size: 9, weight: .bold, design: .rounded))
                    .tracking(1.1)
                    .foregroundStyle(SpeedometerStyle.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 200 : 104), spacing: 8)], spacing: 8) {
                    ForEach(SpeedometerDialStyle.curated) { style in
                        dialOption(style)
                    }
                }
            }
        }
        .padding(15)
        .veluraContentCard(cornerRadius: 21)
    }

    private func themeOption(_ theme: AppearanceTheme) -> some View {
        let isSelected = appearance.appearanceMode == .palette && appearance.theme == theme
        return Button {
            withAnimation(VeluraMotion.animation(VeluraMotion.selection, reduceMotion: reduceMotion)) {
                appearance.theme = theme
                appearance.appearanceMode = .palette
            }
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                themePreview(theme)
                    .dynamicTypeSize(.large)
                    .frame(height: 58)
                HStack(alignment: .top, spacing: 3) {
                    Text(theme.title)
                        .modifier(AdaptiveFont(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(SpeedometerStyle.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .modifier(AdaptiveFont(size: 10, weight: .semibold))
                            .foregroundStyle(theme.accent)
                            .transition(VeluraMotion.transition(.scale(scale: 0.7).combined(with: .opacity), reduceMotion: reduceMotion))
                    }
                }
            }
            .padding(7)
            .frame(maxWidth: .infinity)
            .background(isSelected ? theme.accent.opacity(0.14) : SpeedometerStyle.foreground.opacity(0.03), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(isSelected ? theme.accent.opacity(0.75) : SpeedometerStyle.foreground.opacity(0.09), lineWidth: isSelected ? 1.3 : 1)
            }
        }
        .buttonStyle(VeluraGlassPressButtonStyle())
        .accessibilityLabel("\(theme.title) app theme")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func themePreview(_ theme: AppearanceTheme) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(theme.background)
            GaugeArc(progress: 1)
                .stroke(theme.foreground.opacity(0.16), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .frame(width: 55, height: 52)
                .offset(y: 7)
            GaugeArc(progress: gaugePreviewProgress)
                .stroke(theme.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .frame(width: 55, height: 52)
                .offset(y: 7)
            VStack(spacing: -2) {
                Text(String(format: "%.0f", displayedSpeed))
                    .modifier(AdaptiveFont(size: 14, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(theme.foreground)
                Text(unit)
                    .modifier(AdaptiveFont(size: 6, weight: .medium, design: .rounded))
                    .foregroundStyle(theme.secondary)
            }
            .offset(y: 3)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .topLeading) {
            Circle()
                .fill(theme.mint)
                .frame(width: 5, height: 5)
                .shadow(color: theme.mint.opacity(0.6), radius: 3)
                .padding(6)
        }
    }

    private func dialOption(_ style: SpeedometerDialStyle) -> some View {
        let isSelected = appearance.dialStyle == style
        return Button {
            withAnimation(VeluraMotion.animation(VeluraMotion.selection, reduceMotion: reduceMotion)) { appearance.dialStyle = style }
        } label: {
            VStack(spacing: 5) {
                dialPreview(style)
                    .dynamicTypeSize(.large)
                    .frame(height: 47)
                HStack(alignment: .top, spacing: 3) {
                    Text(style.curatedTitle)
                        .modifier(AdaptiveFont(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(SpeedometerStyle.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .modifier(AdaptiveFont(size: 10, weight: .semibold))
                            .foregroundStyle(SpeedometerStyle.accent)
                            .transition(VeluraMotion.transition(.scale(scale: 0.7).combined(with: .opacity), reduceMotion: reduceMotion))
                    }
                }
            }
            .padding(7)
            .frame(maxWidth: .infinity)
            .background(isSelected ? SpeedometerStyle.accent.opacity(0.14) : SpeedometerStyle.foreground.opacity(0.03), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(isSelected ? SpeedometerStyle.accent.opacity(0.75) : SpeedometerStyle.foreground.opacity(0.09), lineWidth: isSelected ? 1.3 : 1)
            }
        }
        .buttonStyle(VeluraGlassPressButtonStyle())
        .accessibilityLabel("\(style.curatedTitle) speedometer dial")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func dialPreview(_ style: SpeedometerDialStyle) -> some View {
        switch style {
        case .classic, .minimal, .sport:
            classicDialPreview(style)
        case .segmentedLED:
            segmentedDialPreview
        case .segmentedRing:
            segmentedRingDialPreview
        case .digitalHUD:
            digitalDialPreview
        case .twinRing:
            twinRingDialPreview
        case .fullCircle:
            fullCircleDialPreview
        case .verticalBar:
            verticalBarDialPreview
        }
    }

    private func classicDialPreview(_ style: SpeedometerDialStyle) -> some View {
        ZStack {
            GaugeArc(progress: 1)
                .stroke(SpeedometerStyle.foreground.opacity(0.14), style: StrokeStyle(lineWidth: style.trackWidth * 0.45, lineCap: .round))
                .frame(width: 60, height: 45)
                .offset(y: 5)
            if style == .sport {
                GaugeArc(progress: 1)
                    .trim(from: 0.84, to: 1)
                    .stroke(SpeedometerStyle.warning.opacity(0.72), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .frame(width: 60, height: 45)
                    .offset(y: 5)
            }
            if style.showsTicks {
                GaugeTicks(tickCount: style.tickCount, majorTickInterval: style.majorTickInterval)
                    .stroke(SpeedometerStyle.secondary.opacity(0.72), style: StrokeStyle(lineWidth: 0.75, lineCap: .round))
                    .frame(width: 60, height: 45)
                    .offset(y: 5)
            }
            GaugeArc(progress: gaugePreviewProgress)
                .stroke(SpeedometerStyle.accent, style: StrokeStyle(lineWidth: style.trackWidth * 0.45, lineCap: .round))
                .frame(width: 60, height: 45)
                .offset(y: 5)
            Text(String(format: "%.0f", displayedSpeed))
                .modifier(AdaptiveFont(size: 12, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(SpeedometerStyle.foreground)
                .offset(y: 5)
        }
    }

    private var fullCircleDialPreview: some View {
        ZStack {
            Circle()
                .stroke(SpeedometerStyle.foreground.opacity(0.14), lineWidth: 3)
            Circle()
                .trim(from: 0, to: CGFloat(gaugePreviewProgress))
                .stroke(SpeedometerStyle.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(String(format: "%.0f", displayedSpeed))
                .modifier(AdaptiveFont(size: 8, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(SpeedometerStyle.foreground)
        }
        .frame(width: 42, height: 42)
    }

    private var verticalBarDialPreview: some View {
        HStack(spacing: 6) {
            Text(String(format: "%.0f", displayedSpeed))
                .modifier(AdaptiveFont(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(SpeedometerStyle.foreground)
            ZStack(alignment: .bottom) {
                Capsule().fill(SpeedometerStyle.foreground.opacity(0.14))
                Capsule()
                    .fill(SpeedometerStyle.accent)
                    .frame(height: 32 * CGFloat(gaugePreviewProgress))
            }
            .frame(width: 5, height: 32)
        }
        .frame(width: 60, height: 45)
    }

    private var segmentedDialPreview: some View {
        ZStack {
            SegmentedGaugeArc(
                progress: gaugePreviewProgress,
                activeColor: SpeedometerStyle.accent,
                inactiveColor: SpeedometerStyle.foreground.opacity(0.14),
                segmentCount: 24,
                radiusFraction: 0.43,
                lineWidth: 3
            )
            Text(String(format: "%.0f", displayedSpeed))
                .modifier(AdaptiveFont(size: 10, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(SpeedometerStyle.foreground)
                .offset(y: 5)
        }
        .frame(width: 60, height: 45)
        .offset(y: 5)
    }

    private var segmentedRingDialPreview: some View {
        ZStack {
            SegmentedGaugeRing(
                progress: gaugePreviewProgress,
                activeColor: SpeedometerStyle.accent,
                inactiveColor: SpeedometerStyle.foreground.opacity(0.14),
                segmentCount: 32,
                lineWidth: 3
            )
            Text(String(format: "%.0f", displayedSpeed))
                .modifier(AdaptiveFont(size: 8, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(SpeedometerStyle.foreground)
        }
        .frame(width: 42, height: 42)
    }

    private var digitalDialPreview: some View {
        VStack(spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(String(format: "%.0f", displayedSpeed))
                    .modifier(AdaptiveFont(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                Text(unit)
                    .modifier(AdaptiveFont(size: 5, weight: .medium, design: .rounded))
                    .foregroundStyle(SpeedometerStyle.secondary)
            }
            .foregroundStyle(SpeedometerStyle.foreground)

            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(SpeedometerStyle.foreground.opacity(0.16))
                    Capsule()
                        .fill(SpeedometerStyle.accent)
                        .frame(width: geometry.size.width * CGFloat(gaugePreviewProgress))
                }
            }
            .frame(height: 3)

            HStack {
                Text("0")
                Spacer()
                Text("\(Int(rangeMaximum))")
            }
            .modifier(AdaptiveFont(size: 5, weight: .medium, design: .rounded).monospacedDigit())
            .foregroundStyle(SpeedometerStyle.secondary)
        }
        .frame(width: 60, height: 40)
    }

    private var twinRingDialPreview: some View {
        ZStack {
            GaugeArc(progress: 1, radiusFraction: 0.43)
                .stroke(SpeedometerStyle.foreground.opacity(0.13), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            GaugeArc(progress: gaugePreviewProgress, radiusFraction: 0.43)
                .stroke(SpeedometerStyle.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            GaugeArc(progress: 1, radiusFraction: 0.30)
                .stroke(SpeedometerStyle.foreground.opacity(0.10), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            GaugeArc(progress: gaugePreviewProgress, radiusFraction: 0.30)
                .stroke(SpeedometerStyle.mint, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            Text(String(format: "%.0f", displayedSpeed))
                .modifier(AdaptiveFont(size: 9, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(SpeedometerStyle.foreground)
                .offset(y: 5)
        }
        .frame(width: 60, height: 45)
        .offset(y: 5)
    }

    private var unitSetting: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "speedometer")
                    .modifier(AdaptiveFont(size: 15, weight: .semibold))
                    .foregroundStyle(SpeedometerStyle.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Speed unit")
                        .modifier(AdaptiveFont(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(SpeedometerStyle.foreground)
                    Text("Applies to speed, range and distance")
                        .modifier(AdaptiveFont(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(SpeedometerStyle.secondary)
                }
                Spacer()
            }

            Picker("Speed unit", selection: $usesMiles) {
                Text("km/h").tag(false)
                Text("mph").tag(true)
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Speed unit")
        }
        .padding(15)
        .veluraContentCard(cornerRadius: 21)
    }

    private var speedWarningSetting: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $overspeedWarningEnabled) {
                HStack(spacing: 10) {
                    Image(systemName: "bell.badge.fill")
                        .modifier(AdaptiveFont(size: 15, weight: .semibold))
                        .foregroundStyle(SpeedometerStyle.warning)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Speed warning")
                            .modifier(AdaptiveFont(size: 14, weight: .semibold, design: .rounded))
                            .foregroundStyle(SpeedometerStyle.foreground)
                        Text("Vibrate and highlight above the limit")
                            .modifier(AdaptiveFont(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(SpeedometerStyle.secondary)
                    }
                }
            }
            .tint(SpeedometerStyle.warning)

            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Warning threshold")
                            .modifier(AdaptiveFont(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(SpeedometerStyle.secondary)
                        thresholdValue
                    }
                } else {
                    HStack {
                        Text("Warning threshold")
                            .modifier(AdaptiveFont(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(SpeedometerStyle.secondary)
                        Spacer()
                        thresholdValue
                    }
                }
            }

            Slider(value: Binding(
                get: { displayedWarningThreshold },
                set: { overspeedThresholdKmh = usesMiles ? $0 / 0.621371 : $0 }
            ), in: warningThresholdRange, step: usesMiles ? 5.0 * 0.621371 : 5.0)
            .tint(SpeedometerStyle.warning)
            .accessibilityLabel("Overspeed warning threshold in \(unit)")

            HStack {
                Text(usesMiles ? "12 mph" : "20 km/h")
                Spacer()
                Text(usesMiles ? "149 mph" : "240 km/h")
            }
            .modifier(AdaptiveFont(size: 9, weight: .medium, design: .rounded))
            .foregroundStyle(SpeedometerStyle.secondary.opacity(0.8))
        }
        .padding(15)
        .veluraContentCard(cornerRadius: 21)
    }

    private var thresholdValue: some View {
        Text("\(Int(displayedWarningThreshold.rounded())) \(unit)")
            .modifier(AdaptiveFont(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundStyle(SpeedometerStyle.warning)
            .contentTransition(.numericText())
            .fixedSize(horizontal: false, vertical: true)
    }

    private var gpsStatusSetting: some View {
        Toggle(isOn: $showsGPSStatus) {
            HStack(spacing: 10) {
                Image(systemName: "location.circle")
                    .modifier(AdaptiveFont(size: 16, weight: .semibold))
                    .foregroundStyle(SpeedometerStyle.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("GPS signal")
                        .modifier(AdaptiveFont(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(SpeedometerStyle.foreground)
                    Text("Show signal status on Speed and Test")
                        .modifier(AdaptiveFont(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(SpeedometerStyle.secondary)
                }
            }
        }
        .tint(SpeedometerStyle.accent)
        .padding(15)
        .veluraContentCard(cornerRadius: 21)
        .accessibilityLabel("Show GPS signal status")
    }

    private var dialRangeHeading: some View {
        Text("DIAL RANGE")
            .modifier(AdaptiveFont(size: 10, weight: .bold, design: .rounded))
            .tracking(1.4)
            .foregroundStyle(SpeedometerStyle.secondary)
    }

    private var dialRangeValue: some View {
        Text("0–\(Int(rangeMaximum)) \(unit)")
            .modifier(AdaptiveFont(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundStyle(SpeedometerStyle.accent)
            .contentTransition(.numericText())
            .fixedSize(horizontal: false, vertical: true)
    }

    private var rangePicker: some View {
        VStack(alignment: .leading, spacing: 11) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        dialRangeHeading
                        dialRangeValue
                    }
                } else {
                    HStack {
                        dialRangeHeading
                        Spacer()
                        dialRangeValue
                    }
                }
            }

            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                        rangeButton(20)
                        rangeButton(50)
                        rangeButton(100)
                        customRangeButton
                    }
                } else {
                    HStack(spacing: 4) {
                        rangeButton(20)
                        rangeButton(50)
                        rangeButton(100)
                        customRangeButton
                    }
                }
            }
            .padding(4)
            .background(SpeedometerStyle.foreground.opacity(0.04), in: RoundedRectangle(cornerRadius: dynamicTypeSize.isAccessibilitySize ? 18 : 26, style: .continuous))

            if selectedRange == -1 {
                VStack(spacing: 3) {
                    Slider(value: Binding(
                        get: { Double(customRange) },
                        set: { customRange = Int(($0 / 5).rounded()) * 5 }
                    ), in: 20...240, step: 5)
                    .tint(SpeedometerStyle.accent)
                    .accessibilityLabel("Custom dial maximum")
                    Group {
                        if dynamicTypeSize.isAccessibilitySize {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("DRAG TO SET MAXIMUM")
                                    .tracking(1.1)
                                    .frame(maxWidth: .infinity, alignment: .center)
                                HStack {
                                    Text("20")
                                    Spacer()
                                    Text("240 \(unit)")
                                }
                            }
                        } else {
                            HStack {
                                Text("20")
                                Spacer()
                                Text("DRAG TO SET MAXIMUM")
                                    .tracking(1.1)
                                Spacer()
                                Text("240 \(unit)")
                            }
                        }
                    }
                    .modifier(AdaptiveFont(size: 9, weight: .semibold, design: .rounded))
                    .foregroundStyle(SpeedometerStyle.secondary.opacity(0.8))
                }
                .transition(VeluraMotion.transition(.opacity.combined(with: .move(edge: .top)), reduceMotion: reduceMotion))
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .veluraContentCard(cornerRadius: 21)
        .animation(VeluraMotion.animation(VeluraMotion.selection, reduceMotion: reduceMotion), value: selectedRange)
    }

    private var customRangeButton: some View {
        let isSelected = selectedRange == -1
        return Button {
            withAnimation(VeluraMotion.animation(VeluraMotion.selection, reduceMotion: reduceMotion)) { selectedRange = -1 }
        } label: {
            Text("Custom")
                .modifier(AdaptiveFont(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(isSelected ? SpeedometerStyle.accentForeground : SpeedometerStyle.secondary)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
                .background {
                    if isSelected {
                        Capsule()
                            .fill(SpeedometerStyle.accent)
                            .shadow(color: SpeedometerStyle.accent.opacity(0.28), radius: 8, y: 2)
                            .matchedGeometryEffect(id: "settingsRangeSelection", in: rangeSelectionNamespace)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(VeluraGlassPressButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func rangeButton(_ value: Int) -> some View {
        let isSelected = selectedRange == value
        return Button {
            withAnimation(VeluraMotion.animation(VeluraMotion.selection, reduceMotion: reduceMotion)) { selectedRange = value }
        } label: {
            Text("0–\(value)")
                .modifier(AdaptiveFont(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(isSelected ? SpeedometerStyle.accentForeground : SpeedometerStyle.secondary)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
                .background {
                    if isSelected {
                        Capsule()
                            .fill(SpeedometerStyle.accent)
                            .shadow(color: SpeedometerStyle.accent.opacity(0.28), radius: 8, y: 2)
                            .matchedGeometryEffect(id: "settingsRangeSelection", in: rangeSelectionNamespace)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(VeluraGlassPressButtonStyle())
        .accessibilityLabel("Set dial range from zero to \(value) \(unit)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

}

struct SpeedometerGauge: View {
    @ObservedObject private var appearance = AppAppearance.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let speed: Double
    let maximum: Double
    let dialStyle: SpeedometerDialStyle
    let displayScale: DashboardDisplayScale
    let unit: String
    let isOverspeed: Bool

    private var progress: Double {
        guard maximum > 0 else { return 0 }
        return min(max(speed / maximum, 0), 1)
    }

    var body: some View {
        GeometryReader { proxy in
            let diameter = min(proxy.size.width, proxy.size.height)
            let center = CGPoint(x: proxy.size.width / 2, y: diameter / 2)
            let radius = diameter * 0.43
            let gaugeColor = isOverspeed ? SpeedometerStyle.warning : SpeedometerStyle.accent

            let digitalReadoutSize = min(
                72 * displayScale.readoutMultiplier * dynamicTypeSize.veluraScaleFactor,
                max(44, proxy.size.width * 0.3)
            )
            let digitalUnitSize = min(
                15 * displayScale.readoutMultiplier * dynamicTypeSize.veluraScaleFactor,
                max(12, proxy.size.width * 0.1)
            )
            let dialReadoutSize = min(
                76 * displayScale.readoutMultiplier * dynamicTypeSize.veluraScaleFactor,
                max(44, diameter * 0.44)
            )
            let dialUnitSize = min(
                15 * displayScale.readoutMultiplier * dynamicTypeSize.veluraScaleFactor,
                max(12, diameter * 0.105)
            )
            let dialLabelSize = min(
                12 * dynamicTypeSize.veluraScaleFactor,
                max(10, diameter * 0.07)
            )

            ZStack {
                if dialStyle == .digitalHUD {
                    digitalHUD(gaugeColor: gaugeColor, readoutSize: digitalReadoutSize, unitSize: digitalUnitSize)
                        .frame(width: min(proxy.size.width * 0.94, 420))
                        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                } else if dialStyle == .verticalBar {
                    verticalBarGauge(gaugeColor: gaugeColor, readoutSize: digitalReadoutSize, unitSize: digitalUnitSize)
                        .frame(width: min(proxy.size.width * 0.94, 420), height: min(proxy.size.height * 0.7, 340))
                        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                } else {
                    dialFace(
                        diameter: diameter,
                        center: center,
                        radius: radius,
                        gaugeColor: gaugeColor,
                        readoutSize: dialReadoutSize,
                        unitSize: dialUnitSize,
                        labelSize: dialLabelSize
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Current speed")
            .accessibilityValue("\(Int(speed.rounded())) \(unit)")
            .accessibilityHint(isOverspeed ? "Speed warning active" : "Dial range zero to \(Int(maximum)) \(unit)")
        }
    }

    @ViewBuilder
    private func dialFace(
        diameter: CGFloat,
        center: CGPoint,
        radius: CGFloat,
        gaugeColor: Color,
        readoutSize: CGFloat,
        unitSize: CGFloat,
        labelSize: CGFloat
    ) -> some View {
        ZStack {
            if dialStyle == .fullCircle {
                Circle()
                    .stroke(SpeedometerStyle.foreground.opacity(0.10), lineWidth: dialStyle.trackWidth)
                    .frame(width: diameter, height: diameter)
                    .position(center)
                Circle()
                    .trim(from: 0, to: CGFloat(progress))
                    .stroke(gaugeColor, style: StrokeStyle(lineWidth: dialStyle.trackWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: gaugeColor.opacity(0.42), radius: 10)
                    .frame(width: diameter, height: diameter)
                    .position(center)
                    .animation(VeluraMotion.animation(VeluraMotion.gauge, reduceMotion: reduceMotion), value: progress)
                    .animation(VeluraMotion.animation(VeluraMotion.stateChange, reduceMotion: reduceMotion), value: isOverspeed)
            } else if dialStyle == .twinRing {
                GaugeArc(progress: 1, radiusFraction: 0.43)
                    .stroke(SpeedometerStyle.foreground.opacity(0.10), style: StrokeStyle(lineWidth: dialStyle.trackWidth, lineCap: .round))
                    .frame(width: diameter, height: diameter)
                    .position(center)
                GaugeArc(progress: progress, radiusFraction: 0.43)
                    .stroke(gaugeColor, style: StrokeStyle(lineWidth: dialStyle.trackWidth, lineCap: .round))
                    .shadow(color: gaugeColor.opacity(0.38), radius: 8)
                    .frame(width: diameter, height: diameter)
                    .position(center)
                    .animation(VeluraMotion.animation(VeluraMotion.gauge, reduceMotion: reduceMotion), value: progress)

                let innerColor = isOverspeed ? SpeedometerStyle.warning : SpeedometerStyle.mint
                GaugeArc(progress: 1, radiusFraction: 0.31)
                    .stroke(SpeedometerStyle.foreground.opacity(0.08), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .frame(width: diameter, height: diameter)
                    .position(center)
                GaugeArc(progress: progress, radiusFraction: 0.31)
                    .stroke(innerColor, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .shadow(color: innerColor.opacity(0.35), radius: 6)
                    .frame(width: diameter, height: diameter)
                    .position(center)
                    .animation(VeluraMotion.animation(VeluraMotion.gauge, reduceMotion: reduceMotion), value: progress)
                    .animation(VeluraMotion.animation(VeluraMotion.stateChange, reduceMotion: reduceMotion), value: isOverspeed)
            } else if dialStyle == .segmentedRing {
                SegmentedGaugeRing(
                    progress: progress,
                    activeColor: gaugeColor,
                    inactiveColor: SpeedometerStyle.foreground.opacity(0.15),
                    segmentCount: 72,
                    lineWidth: dialStyle.trackWidth
                )
                .frame(width: diameter, height: diameter)
                .position(center)
                .animation(VeluraMotion.animation(VeluraMotion.gauge, reduceMotion: reduceMotion), value: progress)
                .animation(VeluraMotion.animation(VeluraMotion.stateChange, reduceMotion: reduceMotion), value: isOverspeed)
            } else if dialStyle == .segmentedLED {
                SegmentedGaugeArc(
                    progress: progress,
                    activeColor: gaugeColor,
                    inactiveColor: SpeedometerStyle.foreground.opacity(0.15),
                    segmentCount: 48,
                    radiusFraction: 0.43,
                    lineWidth: dialStyle.trackWidth
                )
                .frame(width: diameter, height: diameter)
                .position(center)
                .animation(VeluraMotion.animation(VeluraMotion.gauge, reduceMotion: reduceMotion), value: progress)
            } else {
                if dialStyle == .sport {
                    GaugeArc(progress: 1)
                        .trim(from: 0.84, to: 1)
                        .stroke(SpeedometerStyle.warning.opacity(0.72), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .frame(width: diameter, height: diameter)
                        .position(center)
                }

                GaugeArc(progress: 1)
                    .stroke(SpeedometerStyle.foreground.opacity(0.10), style: StrokeStyle(lineWidth: dialStyle.trackWidth, lineCap: .round))
                    .frame(width: diameter, height: diameter)
                    .position(center)

                if dialStyle.showsTicks {
                    GaugeTicks(tickCount: dialStyle.tickCount, majorTickInterval: dialStyle.majorTickInterval)
                        .stroke(SpeedometerStyle.foreground.opacity(dialStyle == .sport ? 0.72 : 0.55), style: StrokeStyle(lineWidth: dialStyle == .sport ? 1.4 : 1.25, lineCap: .round))
                        .frame(width: diameter, height: diameter)
                        .position(center)
                }

                GaugeArc(progress: progress)
                    .stroke(gaugeColor, style: StrokeStyle(lineWidth: dialStyle.trackWidth, lineCap: .round))
                    .shadow(color: gaugeColor.opacity(0.42), radius: 10)
                    .frame(width: diameter, height: diameter)
                    .position(center)
                    .animation(VeluraMotion.animation(VeluraMotion.gauge, reduceMotion: reduceMotion), value: progress)
                    .animation(VeluraMotion.animation(VeluraMotion.stateChange, reduceMotion: reduceMotion), value: isOverspeed)

                GaugeIndicatorDot(
                    progress: progress,
                    radius: radius,
                    color: gaugeColor,
                    dotSize: dialStyle == .sport ? 12 : 10
                )
                .frame(width: diameter, height: diameter)
                .position(center)
                .animation(VeluraMotion.animation(VeluraMotion.gauge, reduceMotion: reduceMotion), value: progress)
                .animation(VeluraMotion.animation(VeluraMotion.stateChange, reduceMotion: reduceMotion), value: isOverspeed)
            }

            ForEach(0..<dialStyle.labelCount, id: \.self) { index in
                let fraction = Double(index) / Double(dialStyle.labelCount - 1)
                let angle = (150 + 240 * fraction) * .pi / 180
                let labelRadius = radius * 0.77
                Text(index == dialStyle.labelCount - 1 ? "\(Int(maximum))" : "\(Int(maximum * fraction))")
                    .font(.system(size: labelSize, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(SpeedometerStyle.secondary)
                    .position(x: center.x + cos(angle) * labelRadius, y: center.y + sin(angle) * labelRadius)
            }

            VStack(spacing: 1) {
                Text(String(format: "%.0f", speed))
                    .font(.system(size: readoutSize, weight: .light, design: .rounded).monospacedDigit())
                    .foregroundStyle(isOverspeed ? SpeedometerStyle.warning : SpeedometerStyle.foreground)
                    .contentTransition(.numericText())
                    .minimumScaleFactor(0.68)
                    .lineLimit(1)
                Text(unit)
                    .font(.system(size: unitSize, weight: .medium, design: .rounded))
                    .foregroundStyle(SpeedometerStyle.secondary)
            }
            .position(x: center.x, y: center.y + 2)
            .animation(VeluraMotion.animation(VeluraMotion.stateChange, reduceMotion: reduceMotion), value: speed)
            .animation(VeluraMotion.animation(VeluraMotion.stateChange, reduceMotion: reduceMotion), value: isOverspeed)
        }
    }

    private func verticalBarGauge(gaugeColor: Color, readoutSize: CGFloat, unitSize: CGFloat) -> some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("LIVE SPEED")
                    .modifier(AdaptiveFont(size: 10, weight: .bold, design: .rounded))
                    .tracking(1.3)
                    .foregroundStyle(SpeedometerStyle.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(String(format: "%.0f", speed))
                        .font(.system(size: readoutSize, weight: .light, design: .rounded).monospacedDigit())
                        .foregroundStyle(isOverspeed ? SpeedometerStyle.warning : SpeedometerStyle.foreground)
                        .contentTransition(.numericText())
                        .minimumScaleFactor(0.65)
                        .lineLimit(1)
                    Text(unit)
                        .font(.system(size: unitSize, weight: .medium, design: .rounded))
                        .foregroundStyle(SpeedometerStyle.secondary)
                }
            }
            Spacer(minLength: 0)
            VStack(spacing: 5) {
                Text("\(Int(maximum))")
                GeometryReader { geometry in
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(SpeedometerStyle.foreground.opacity(0.13))
                        if progress > 0 {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(gaugeColor)
                                .frame(height: max(6, geometry.size.height * CGFloat(progress)))
                                .shadow(color: gaugeColor.opacity(0.35), radius: 6)
                        }
                    }
                    .padding(.vertical, 3)
                }
                .frame(width: 14, height: 128)
                Text("0")
            }
            .modifier(AdaptiveFont(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundStyle(SpeedometerStyle.secondary)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .veluraGlassCard(cornerRadius: 26, tint: isOverspeed ? SpeedometerStyle.warning.opacity(0.14) : nil)
        .animation(VeluraMotion.animation(VeluraMotion.gauge, reduceMotion: reduceMotion), value: progress)
        .animation(VeluraMotion.animation(VeluraMotion.stateChange, reduceMotion: reduceMotion), value: speed)
        .animation(VeluraMotion.animation(VeluraMotion.stateChange, reduceMotion: reduceMotion), value: isOverspeed)
    }

    private func digitalHUD(gaugeColor: Color, readoutSize: CGFloat, unitSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack {
                Text("LIVE SPEED")
                    .modifier(AdaptiveFont(size: 10, weight: .bold, design: .rounded))
                    .tracking(1.3)
                    .foregroundStyle(SpeedometerStyle.secondary)
                Spacer()
                Image(systemName: "waveform.path")
                    .modifier(AdaptiveFont(size: 13, weight: .semibold))
                    .foregroundStyle(gaugeColor)
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(String(format: "%.0f", speed))
                    .font(.system(size: readoutSize, weight: .light, design: .rounded).monospacedDigit())
                    .foregroundStyle(isOverspeed ? SpeedometerStyle.warning : SpeedometerStyle.foreground)
                    .contentTransition(.numericText())
                    .minimumScaleFactor(0.68)
                    .lineLimit(1)
                Text(unit)
                    .font(.system(size: unitSize, weight: .medium, design: .rounded))
                    .foregroundStyle(SpeedometerStyle.secondary)
            }

            HStack(spacing: 10) {
                Text("0")
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(SpeedometerStyle.foreground.opacity(0.14))
                        Capsule()
                            .fill(gaugeColor)
                            .frame(width: geometry.size.width * CGFloat(progress))
                    }
                }
                .frame(height: 8)
                Text("\(Int(maximum))")
            }
            .modifier(AdaptiveFont(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundStyle(SpeedometerStyle.secondary)
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .veluraGlassCard(cornerRadius: 26, tint: isOverspeed ? SpeedometerStyle.warning.opacity(0.14) : nil)
        .animation(VeluraMotion.animation(VeluraMotion.gauge, reduceMotion: reduceMotion), value: progress)
        .animation(VeluraMotion.animation(VeluraMotion.stateChange, reduceMotion: reduceMotion), value: speed)
        .animation(VeluraMotion.animation(VeluraMotion.stateChange, reduceMotion: reduceMotion), value: isOverspeed)
    }
}

private struct GaugeIndicatorDot: View, Animatable {
    var progress: Double
    let radius: CGFloat
    let color: Color
    let dotSize: CGFloat

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        GeometryReader { proxy in
            let center = CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2)
            let bounded = min(max(progress, 0), 1)
            let angle = (150 + 240 * bounded) * .pi / 180
            Circle()
                .fill(color)
                .frame(width: dotSize, height: dotSize)
                .shadow(color: color.opacity(0.75), radius: 8)
                .position(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
        }
        .accessibilityHidden(true)
    }
}

private struct GaugeArc: Shape {
    var progress: Double
    var radiusFraction: CGFloat = 0.43

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) * radiusFraction
        var path = Path()
        path.addArc(
            center: center,
            radius: radius,
            startAngle: .degrees(150),
            endAngle: .degrees(150 + 240 * min(max(progress, 0), 1)),
            clockwise: false
        )
        return path
    }
}

private struct SegmentedGaugeRing: View, Animatable {
    var progress: Double
    let activeColor: Color
    let inactiveColor: Color
    let segmentCount: Int
    let lineWidth: CGFloat

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) * 0.43
            let segmentStep = 360.0 / Double(segmentCount)
            let segmentSweep = segmentStep * 0.66
            let boundedProgress = min(max(progress, 0), 1)
            let exactActiveCount = boundedProgress * Double(segmentCount)

            for index in 0..<segmentCount {
                let start = -90 + segmentStep * Double(index)
                var segment = Path()
                segment.addArc(
                    center: center,
                    radius: radius,
                    startAngle: .degrees(start),
                    endAngle: .degrees(start + segmentSweep),
                    clockwise: false
                )
                let fillAmount = min(max(exactActiveCount - Double(index), 0), 1)
                let color = fillAmount > 0 ? activeColor.opacity(0.28 + 0.72 * fillAmount) : inactiveColor
                context.stroke(segment, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

private struct SegmentedGaugeArc: View, Animatable {
    var progress: Double
    let activeColor: Color
    let inactiveColor: Color
    let segmentCount: Int
    let radiusFraction: CGFloat
    let lineWidth: CGFloat

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) * radiusFraction
            let segmentStep = 240.0 / Double(segmentCount)
            let segmentSweep = segmentStep * 0.68
            let boundedProgress = min(max(progress, 0), 1)
            let exactActiveCount = boundedProgress * Double(segmentCount)

            for index in 0..<segmentCount {
                let start = 150 + segmentStep * Double(index)
                var segment = Path()
                segment.addArc(
                    center: center,
                    radius: radius,
                    startAngle: .degrees(start),
                    endAngle: .degrees(start + segmentSweep),
                    clockwise: false
                )
                let fillAmount = min(max(exactActiveCount - Double(index), 0), 1)
                let color = fillAmount > 0 ? activeColor.opacity(0.28 + 0.72 * fillAmount) : inactiveColor
                context.stroke(segment, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

private struct GaugeTicks: Shape {
    let tickCount: Int
    let majorTickInterval: Int

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) * 0.43
        let minorTickInterval = max(1, majorTickInterval / 2)
        var path = Path()
        for index in 0...tickCount {
            let angle = (150 + 240 * Double(index) / Double(tickCount)) * .pi / 180
            let tickLength: CGFloat
            if index.isMultiple(of: majorTickInterval) {
                tickLength = tickCount > 40 ? 17 : 15
            } else if index.isMultiple(of: minorTickInterval) {
                tickLength = 10
            } else {
                tickLength = 5.5
            }
            let outer = radius
            let inner = radius - tickLength
            path.move(to: CGPoint(x: center.x + cos(angle) * outer, y: center.y + sin(angle) * outer))
            path.addLine(to: CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner))
        }
        return path
    }
}

#Preview {
    ContentView()
}

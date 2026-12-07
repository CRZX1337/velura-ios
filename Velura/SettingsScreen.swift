import SwiftUI

/// Settings, appearance and dial pickers, split out of `ContentView` so the
/// shell only owns tabs, the drive screen and the alerts.
struct SettingsScreen: View {
    @ObservedObject var model: SpeedometerModel
    @ObservedObject private var appearance = AppAppearance.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @AppStorage("speedometer.usesMiles") private var usesMiles = false
    @AppStorage("speedometer.selectedRange") private var selectedRange = 100
    @AppStorage("speedometer.customRange") private var customRange = 160
    @AppStorage("speedometer.keepScreenAwake") private var keepScreenAwake = true
    @AppStorage("speedometer.overspeed.enabled") private var overspeedWarningEnabled = false
    @AppStorage("speedometer.overspeed.thresholdKmh") private var overspeedThresholdKmh = 100.0

    @Namespace private var rangeSelectionNamespace

    private var unit: String { usesMiles ? "mph" : "km/h" }
    private var unitConversion: Double { usesMiles ? 0.621371 : 1 }
    private var rangeMaximum: Double { Double(selectedRange == -1 ? customRange : selectedRange) }
    private var displayedRangeMaximum: Double { usesMiles ? rangeMaximum * 0.621371 : rangeMaximum }
    private var displayedWarningThreshold: Double { usesMiles ? overspeedThresholdKmh * 0.621371 : overspeedThresholdKmh }
    private var warningThresholdRange: ClosedRange<Double> {
        let conversion = usesMiles ? 0.621371 : 1.0
        return (20.0 * conversion)...(240.0 * conversion)
    }
    private var gaugePreviewProgress: Double {
        guard rangeMaximum > 0 else { return 0 }
        return min(max(displayedSpeed / rangeMaximum, 0), 1)
    }
    private var displayedSpeed: Double {
        model.displaySpeedKmh * (usesMiles ? 0.621371 : 1)
    }

    var body: some View { settingsScreen }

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
                        .transition(
                            VeluraMotion.transition(.opacity.combined(with: .move(edge: .top)), reduceMotion: reduceMotion)
                        )
                }
            }
            .animation(
                VeluraMotion.animation(VeluraMotion.stateChange, reduceMotion: reduceMotion),
                value: overspeedWarningEnabled
            )

            Section("Display") {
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
                        value: "\(appearance.appearanceMode.title) · \(appearance.dialStyle.curatedTitle)"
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
        appearanceSection
    }

    private var displayedRangeMaximum: Double {
        usesMiles ? rangeMaximum * 0.621371 : rangeMaximum
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }
    private var appearanceSection: some View {
        Form {
            Section("Appearance") {
                Picker("Appearance", selection: $appearance.appearanceMode) {
                    ForEach(AppAppearanceMode.uiCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("Dial") {
                ForEach(SpeedometerDialStyle.curated) { style in
                    Button {
                        withAnimation(VeluraMotion.animation(VeluraMotion.selection, reduceMotion: reduceMotion)) {
                            appearance.dialStyle = style
                        }
                    } label: {
                        HStack(spacing: 14) {
                            dialPreview(style)
                                .dynamicTypeSize(.large)
                                .frame(width: 68, height: 46)

                            Text(style.curatedTitle)
                                .foregroundStyle(SpeedometerStyle.foreground)

                            Spacer()

                            if appearance.dialStyle == style {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(SpeedometerStyle.accent)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(appearance.dialStyle == style ? .isSelected : [])
                }
            }

            Section {
                Text("Velura follows the system appearance. Light and Dark override it.")
                    .font(.footnote)
                    .foregroundStyle(SpeedometerStyle.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .background {
            VeluraAmbientBackdrop(intensity: 0.12)
        }
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
        .scrollEdgeEffectStyle(.soft, for: .top)
    }

    @ViewBuilder
    private func dialPreview(_ style: SpeedometerDialStyle) -> some View {
        switch style {
        case .classic, .minimal:
            classicDialPreview(style)
        case .digitalHUD:
            digitalDialPreview
        }
    }

    private func classicDialPreview(_ style: SpeedometerDialStyle) -> some View {
        ZStack {
            GaugeArc(progress: 1)
                .stroke(SpeedometerStyle.foreground.opacity(0.14), style: StrokeStyle(lineWidth: style.trackWidth * 0.45, lineCap: .round))
                .frame(width: 60, height: 45)
                .offset(y: 5)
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
                .modifier(AdaptiveFont(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(SpeedometerStyle.foreground)
                .offset(y: 5)
        }
    }

    private var digitalDialPreview: some View {
        VStack(spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(String(format: "%.0f", displayedSpeed))
                    .modifier(AdaptiveFont(size: 13, weight: .semibold).monospacedDigit())
                Text(unit)
                    .modifier(AdaptiveFont(size: 5, weight: .medium))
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
            .modifier(AdaptiveFont(size: 5, weight: .medium).monospacedDigit())
            .foregroundStyle(SpeedometerStyle.secondary)
        }
        .frame(width: 60, height: 40)
    }

    private var dialRangeHeading: some View {
        Text("DIAL RANGE")
            .modifier(AdaptiveFont(size: 10, weight: .bold))
            .tracking(1.4)
            .foregroundStyle(SpeedometerStyle.secondary)
    }

    private var dialRangeValue: some View {
        Text("0–\(Int(rangeMaximum)) \(unit)")
            .modifier(AdaptiveFont(size: 11, weight: .semibold).monospacedDigit())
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
                    .modifier(AdaptiveFont(size: 9, weight: .semibold))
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
                .modifier(AdaptiveFont(size: 11, weight: .semibold))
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
                .modifier(AdaptiveFont(size: 11, weight: .semibold).monospacedDigit())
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

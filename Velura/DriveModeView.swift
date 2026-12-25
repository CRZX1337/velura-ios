import MapKit
import SwiftUI
import UIKit

enum DriveModeLayout: String, CaseIterable, Identifiable {
    case classic
    case navigation

    var id: String { rawValue }

    /// Cockpit and Map are the two product layouts.
    static var visibleCases: [DriveModeLayout] { [.classic, .navigation] }

    /// "modern" was the retired third layout. Keep it decodable so existing
    /// installs land on Cockpit instead of falling back to a default silently.
    init?(rawValue: String) {
        switch rawValue {
        case "classic", "modern": self = .classic
        case "navigation": self = .navigation
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .classic: "Cockpit"
        case .navigation: "Map"
        }
    }

    var fullTitle: String {
        switch self {
        case .classic: "Cockpit"
        case .navigation: "Map"
        }
    }

    var symbol: String {
        switch self {
        case .classic: "gauge.with.dots.needle.67percent"
        case .navigation: "map"
        }
    }
}

enum DriveModeMapCameraMode: Equatable {
    case followUser
    case followHeading
    case overview
    case manual
}

struct DriveModeView: View {
    @ObservedObject var model: SpeedometerModel
    @ObservedObject var media: DriveMediaController
    @ObservedObject var navigation: InAppNavigationController
    @ObservedObject private var appearance = AppAppearance.shared

    @AppStorage("speedometer.usesMiles") private var usesMiles = false
    @AppStorage("speedometer.selectedRange") private var selectedRange = 100
    @AppStorage("speedometer.customRange") private var customRange = 160
    @AppStorage("speedometer.driveMode.layout") private var layoutRawValue = DriveModeLayout.classic.rawValue
    @AppStorage("speedometer.driveMode.showsMediaWidget") private var showsMediaWidget = true
    @AppStorage("speedometer.driveMode.destination") private var savedDestination = ""

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL

    @Namespace private var layoutSelectionNamespace
    @Namespace private var cockpitHeaderNamespace
    @Namespace private var cockpitActionsNamespace

    @State private var cameraPosition: MapCameraPosition = .userLocation(followsHeading: true, fallback: .automatic)
    @State private var cameraMode: DriveModeMapCameraMode = .followHeading
    @State private var isProgrammaticCameraUpdate = false
    @State private var showingEndConfirmation = false
    @State private var showingExitConfirmation = false
    @State private var showingNavigationSheet = false
    @State private var showingSpotifySetupSheet = false
    @State private var spotifyClientIDDraft = ""
    @State private var hasAppeared = false

    let onClose: () -> Void

    private var selectedLayout: DriveModeLayout {
        DriveModeLayout(rawValue: layoutRawValue) ?? .classic
    }

    private var conversion: Double { usesMiles ? 0.621371 : 1 }
    private var speedUnit: String { usesMiles ? "mph" : "km/h" }
    private var distanceUnit: String { usesMiles ? "mi" : "km" }
    private var rangeMaximum: Double { Double(selectedRange == -1 ? customRange : selectedRange) }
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

    private var routeSegments: [[CLLocationCoordinate2D]] {
        var segments: [[CLLocationCoordinate2D]] = []
        var currentSegmentIndex: Int?
        for point in model.routeCoordinates {
            if currentSegmentIndex != point.segmentIndex {
                segments.append([])
                currentSegmentIndex = point.segmentIndex
            }
            segments[segments.count - 1].append(CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude))
        }
        return segments
    }

    private var routeRegion: MKCoordinateRegion {
        let points = model.routeCoordinates
        guard !points.isEmpty else {
            return MKCoordinateRegion(
                center: model.currentCoordinate() ?? CLLocationCoordinate2D(latitude: 0, longitude: 0),
                span: MKCoordinateSpan(latitudeDelta: 0.015, longitudeDelta: 0.015)
            )
        }
        let minLat = points.map(\.latitude).min() ?? 0
        let maxLat = points.map(\.latitude).max() ?? 0
        let minLon = points.map(\.longitude).min() ?? 0
        let maxLon = points.map(\.longitude).max() ?? 0
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(
                latitudeDelta: max(0.008, (maxLat - minLat) * 1.45),
                longitudeDelta: max(0.008, (maxLon - minLon) * 1.45)
            )
        )
    }

    var body: some View {
        GeometryReader { geometry in
            let isLandscape = geometry.size.width > geometry.size.height
            let horizontalInset: CGFloat = geometry.size.width < 380 ? 14 : (isLandscape ? 22 : 18)

            ZStack {
                if selectedLayout == .navigation {
                    cockpitMap
                        .transition(VeluraMotion.transition(.opacity, reduceMotion: reduceMotion))
                } else {
                    VeluraAmbientBackdrop(
                        intensity: speedIntensity,
                        isWarning: model.isOverspeedWarningActive,
                        isActive: model.isSessionActive
                    )
                    .transition(VeluraMotion.transition(.opacity, reduceMotion: reduceMotion))
                }

                VStack(spacing: isLandscape ? 10 : 14) {
                    topBar(isLandscape: isLandscape)
                        .offset(y: (hasAppeared || reduceMotion) ? 0 : -8)

                    TimelineView(.animation(minimumInterval: 1, paused: !model.isSessionActive)) { context in
                        switch selectedLayout {
                        case .classic:
                            classicCockpit(size: geometry.size, isLandscape: isLandscape, now: context.date)
                                .transition(VeluraMotion.transition(.opacity.combined(with: .scale(scale: 0.98)), reduceMotion: reduceMotion))
                        case .navigation:
                            navigationCockpitOverlay(isLandscape: isLandscape, now: context.date)
                                .transition(VeluraMotion.transition(.opacity, reduceMotion: reduceMotion))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if showsMediaWidget && !(isLandscape && selectedLayout == .navigation) {
                        mediaWidgetBar
                            .transition(VeluraMotion.transition(.move(edge: .bottom).combined(with: .opacity), reduceMotion: reduceMotion))
                    }

                    bottomControlBar(isLandscape: isLandscape)
                        .offset(y: (hasAppeared || reduceMotion) ? 0 : 8)
                }
                .padding(.horizontal, horizontalInset)
                .padding(.top, isLandscape ? 8 : 10)
                .padding(.bottom, bottomInset(isLandscape: isLandscape))
                .frame(maxWidth: isLandscape ? 920 : 560)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .preferredColorScheme(appearance.preferredColorScheme)
        .sensoryFeedback(.selection, trigger: layoutRawValue)
        .sensoryFeedback(.impact(weight: .medium), trigger: model.isSessionActive)
        .animation(VeluraMotion.animation(VeluraMotion.morph, reduceMotion: reduceMotion), value: layoutRawValue)
        .animation(VeluraMotion.animation(VeluraMotion.content, reduceMotion: reduceMotion), value: showsMediaWidget)
        .onAppear {
            if showsMediaWidget {
                media.startMonitoring()
            }
            withAnimation(VeluraMotion.animation(VeluraMotion.content, reduceMotion: reduceMotion)) {
                hasAppeared = true
            }
        }
        .onChange(of: showsMediaWidget) { _, visible in
            if visible {
                media.startMonitoring()
            } else {
                media.stopMonitoring()
            }
        }
        .onChange(of: model.routeCoordinates.count) { _, _ in
            navigation.updateGuidance(userCoordinate: model.currentCoordinate())
        }
        .task(id: navigation.guidance != nil) {
            // Guidance must keep advancing while the car is stopped, paused or
            // recording is off. Keying this to route points froze the last
            // instruction until the next point was appended.
            guard navigation.guidance != nil else { return }
            while !Task.isCancelled {
                navigation.updateGuidance(userCoordinate: model.currentCoordinate())
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onDisappear {
            media.stopMonitoring()
            navigation.cancelPendingRequests()
        }
        .confirmationDialog("Finish this drive?", isPresented: $showingEndConfirmation, titleVisibility: .visible) {
            Button("Finish & save drive", role: .destructive) {
                model.finishSession()
            }
            Button("Keep driving", role: .cancel) { }
        } message: {
            Text("The recorded drive summary and route will be saved to your history.")
        }
        .confirmationDialog("Leave Drive Mode?", isPresented: $showingExitConfirmation, titleVisibility: .visible) {
            Button("Leave and stop navigation", role: .destructive) {
                navigation.stopNavigation()
                onClose()
            }
            Button("Stay", role: .cancel) { }
        } message: {
            Text("An in-app route is running. Leaving Drive Mode ends it.")
        }
        .sheet(isPresented: $showingNavigationSheet) {
            inAppNavigationSheet
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingSpotifySetupSheet) {
            spotifySetupSheet
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Top Bar

    /// Closing the cover tears down the sheet's view-scoped controllers, so a
    /// running route would be destroyed by a stray tap next to the layout pill.
    private func requestClose() {
        if navigation.guidance != nil {
            showingExitConfirmation = true
        } else {
            onClose()
        }
    }

    /// MapKit draws its logo and Legal link in the bottom-leading corner.
    /// Reserve that band instead of covering it with the control stack.
    private func bottomInset(isLandscape: Bool) -> CGFloat {
        let base: CGFloat = isLandscape ? 8 : 12
        return selectedLayout == .navigation ? base + 24 : base
    }

    private func topBar(isLandscape: Bool) -> some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button(action: requestClose) {
                    Image(systemName: "xmark")
                        .modifier(AdaptiveFont(size: 16, weight: .semibold))
                        .foregroundStyle(SpeedometerStyle.foreground)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .veluraGlassCircle(interactive: true)
                        .glassEffectID("drive-mode-close", in: cockpitHeaderNamespace)
                }
                .buttonStyle(VeluraGlassPressButtonStyle())
                .accessibilityLabel("Exit Drive Mode")

                layoutSwitcher

                Spacer(minLength: 4)

                // The drive state is the primary status: it stays visible in
                // both orientations. GPS accuracy folds into the same pill in
                // portrait, where there is no room for a second capsule.
                driveStatePill
                if isLandscape {
                    gpsBadgeCompact
                }

                Menu {
                    Toggle(isOn: $showsMediaWidget) {
                        Label("Music widget", systemImage: "music.note")
                    }

                    Menu("Music source") {
                        ForEach(DriveMediaSource.allCases) { source in
                            Button {
                                media.source = source
                                if !showsMediaWidget { showsMediaWidget = true }
                            } label: {
                                Label(
                                    media.source == source ? "\(source.title) (Active)" : source.title,
                                    systemImage: source.symbol
                                )
                            }
                        }
                        if media.source == .spotify {
                            Divider()
                            Button {
                                spotifyClientIDDraft = media.spotifyClientID
                                showingSpotifySetupSheet = true
                            } label: {
                                Label("Spotify settings", systemImage: "gearshape")
                            }
                        }
                    }

                    Divider()

                    Button {
                        navigation.searchQuery = savedDestination
                        showingNavigationSheet = true
                    } label: {
                        Label("In-app navigation", systemImage: "magnifyingglass")
                    }

                    if navigation.guidance != nil {
                        Button(role: .destructive) {
                            navigation.stopNavigation()
                        } label: {
                            Label("Stop navigation", systemImage: "xmark.circle")
                        }
                    }

                    if !savedDestination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            openAppleMaps(destination: savedDestination)
                        } label: {
                            Label("Open \"\(savedDestination)\" in Apple Maps", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .modifier(AdaptiveFont(size: 16, weight: .semibold))
                        .foregroundStyle(SpeedometerStyle.foreground)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .veluraGlassCircle(interactive: true)
                        .glassEffectID("drive-mode-more", in: cockpitHeaderNamespace)
                }
                .accessibilityLabel("Drive Mode options")
            }
        }
    }

    private var layoutSwitcher: some View {
        HStack(spacing: 3) {
            ForEach(DriveModeLayout.visibleCases) { layout in
                let isSelected = selectedLayout == layout
                Button {
                    withAnimation(VeluraMotion.animation(VeluraMotion.selection, reduceMotion: reduceMotion)) {
                        layoutRawValue = layout.rawValue
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: layout.symbol)
                            .modifier(AdaptiveFont(size: 12, weight: .semibold))
                        if !dynamicTypeSize.isAccessibilitySize {
                            Text(layout.title)
                                .modifier(AdaptiveFont(size: 12, weight: .semibold))
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(isSelected ? SpeedometerStyle.accentForeground : SpeedometerStyle.foreground.opacity(0.78))
                    .padding(.horizontal, 11)
                    .frame(minHeight: 38)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(SpeedometerStyle.accent)
                                .matchedGeometryEffect(id: "driveModeLayoutSelection", in: layoutSelectionNamespace)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(VeluraGlassPressButtonStyle())
                .accessibilityLabel(layout.fullTitle)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .glassEffectID("drive-mode-layout", in: cockpitHeaderNamespace)
    }

    private var driveStatePill: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(driveStateColor)
                .frame(width: 8, height: 8)
                .shadow(color: driveStateColor.opacity(0.55), radius: 4)
            Text(model.driveState.badgeTitle)
                .modifier(AdaptiveFont(size: 11, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(SpeedometerStyle.foreground)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            if model.isGPSReadingReliable {
                Text(gpsShortLabel)
                    .modifier(AdaptiveFont(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(SpeedometerStyle.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 40)
        .fixedSize(horizontal: true, vertical: false)
        .veluraGlassCapsule()
        .glassEffectID("drive-mode-state", in: cockpitHeaderNamespace)
    }

    private var driveStateColor: Color {
        switch model.driveState {
        case .active: SpeedometerStyle.mint
        case .paused: Color.orange
        case .finishing: SpeedometerStyle.accent
        case .idle: SpeedometerStyle.secondary
        }
    }

    private var gpsBadgeCompact: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(model.isGPSReadingReliable ? SpeedometerStyle.mint : Color.orange)
                .frame(width: 8, height: 8)
            Text(gpsShortLabel)
                .modifier(AdaptiveFont(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(SpeedometerStyle.foreground)
                .lineLimit(1)
        }
        .padding(.horizontal, 11)
        .frame(minHeight: 40)
        .veluraGlassCapsule()
        .glassEffectID("drive-mode-gps", in: cockpitHeaderNamespace)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(model.gpsStatusTitle), \(model.gpsStatusDetail)")
    }

    private var gpsShortLabel: String {
        if model.isGPSReadingReliable {
            return "±\(Int(model.horizontalAccuracy.rounded()))m"
        }
        return model.isSessionActive ? "GPS…" : "GPS"
    }


    // MARK: - Cockpit band + strip

    private var hasCockpitRoute: Bool {
        !model.routeCoordinates.isEmpty
            || !navigation.routeCoordinates.isEmpty
            || navigation.guidance != nil
    }

    private var cockpitRouteBand: some View {
        // Drawing the recorded path costs nothing; a second live Map at 96 pt
        // was enough to make the CI simulator unstable.
        GeometryReader { geometry in
            let points = bandCoordinates
            let bounds = bandBounds(points)

            ZStack {
                SpeedometerStyle.foreground.opacity(0.04)

                if points.count > 1 {
                    Canvas { context, size in
                        var path = Path()
                        for (index, point) in points.enumerated() {
                            let position = bandPosition(point, bounds: bounds, size: size)
                            if index == 0 {
                                path.move(to: position)
                            } else {
                                path.addLine(to: position)
                            }
                        }
                        context.stroke(
                            path,
                            with: .color(SpeedometerStyle.accent),
                            style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)
                        )
                    }
                    .padding(10)
                }

                VStack {
                    HStack {
                        Label("Live route", systemImage: "location.north.line.fill")
                            .modifier(AdaptiveFont(size: 11, weight: .semibold))
                            .foregroundStyle(SpeedometerStyle.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .veluraContentCapsule()
                        Spacer()
                    }
                    Spacer()
                }
                .padding(8)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: VeluraTheme.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: VeluraTheme.Radius.card, style: .continuous)
                .stroke(VeluraTheme.Color.hairline, lineWidth: 0.5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Live route preview")
    }

    private var bandCoordinates: [CLLocationCoordinate2D] {
        let recorded = model.routeCoordinates.map {
            CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
        }
        if recorded.count > 1 { return recorded }
        return navigation.routeCoordinates
    }

    private func bandBounds(_ points: [CLLocationCoordinate2D]) -> (minLat: Double, maxLat: Double, minLon: Double, maxLon: Double) {
        let lats = points.map(\.latitude)
        let lons = points.map(\.longitude)
        return (
            lats.min() ?? 0,
            lats.max() ?? 1,
            lons.min() ?? 0,
            lons.max() ?? 1
        )
    }

    private func bandPosition(
        _ point: CLLocationCoordinate2D,
        bounds: (minLat: Double, maxLat: Double, minLon: Double, maxLon: Double),
        size: CGSize
    ) -> CGPoint {
        let latSpan = max(bounds.maxLat - bounds.minLat, 0.0001)
        let lonSpan = max(bounds.maxLon - bounds.minLon, 0.0001)
        let x = (point.longitude - bounds.minLon) / lonSpan * size.width
        let y = (bounds.maxLat - point.latitude) / latSpan * size.height
        return CGPoint(x: x, y: y)
    }

    private func cockpitMetricStrip(
        avgSpeed: Double,
        topSpeed: Double,
        distance: Double,
        duration: TimeInterval
    ) -> some View {
        HStack(spacing: 0) {
            cockpitStripMetric("AVG", value: "\(Int(avgSpeed.rounded())) \(speedUnit)")
            cockpitStripDivider
            cockpitStripMetric("MAX", value: "\(Int(topSpeed.rounded())) \(speedUnit)")
            cockpitStripDivider
            cockpitStripMetric("DIST", value: String(format: "%.1f %@", distance, distanceUnit))
            cockpitStripDivider
            cockpitStripMetric("TIME", value: cockpitDuration(duration))
        }
        .padding(.vertical, 12)
        .veluraContentCard(cornerRadius: VeluraTheme.Radius.card)
    }

    private func cockpitStripMetric(_ title: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .modifier(AdaptiveFont(size: 11, weight: .semibold))
                .foregroundStyle(SpeedometerStyle.secondary)
                .lineLimit(1)
            Text(value)
                .modifier(AdaptiveFont(size: 16, weight: .semibold).monospacedDigit())
                .foregroundStyle(SpeedometerStyle.foreground)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var cockpitStripDivider: some View {
        Rectangle()
            .fill(SpeedometerStyle.foreground.opacity(0.14))
            .frame(width: 1, height: 26)
    }

    // MARK: - 1. Classic Cockpit


    @ViewBuilder
    private func classicCockpit(size: CGSize, isLandscape: Bool, now: Date) -> some View {
        let avgSpeed = model.averageSpeedKmh(at: now) * conversion
        let duration = model.elapsedTime(at: now)
        let moving = model.movingTime(at: now)

        if isLandscape {
            HStack(spacing: 18) {
                VeluraGauge(
                    speed: displayedSpeed,
                    maximum: rangeMaximum,
                    unit: speedUnit,
                    style: gaugeStyle,
                    isOverspeed: model.isOverspeedWarningActive
                )
                .frame(maxWidth: size.width * 0.48, maxHeight: .infinity)
                .scaleEffect(reduceMotion ? 1 : (hasAppeared ? 1 : 0.96))
                .opacity(hasAppeared ? 1 : 0)

                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        cockpitMetricTile(title: "AVG SPEED", value: "\(Int(avgSpeed.rounded())) \(speedUnit)", accent: SpeedometerStyle.accent)
                        cockpitMetricTile(title: "MAX SPEED", value: "\(Int(displayedTopSpeed.rounded())) \(speedUnit)", accent: SpeedometerStyle.mint)
                    }
                    HStack(spacing: 10) {
                        cockpitMetricTile(title: "DISTANCE", value: String(format: "%.1f %@", displayedDistance, distanceUnit))
                        cockpitMetricTile(title: "DURATION", value: cockpitDuration(duration))
                    }
                }
                .frame(maxWidth: .infinity)
            }
        } else {
            VStack(spacing: 14) {
                VeluraGauge(
                    speed: displayedSpeed,
                    maximum: rangeMaximum,
                    unit: speedUnit,
                    style: gaugeStyle,
                    isOverspeed: model.isOverspeedWarningActive
                )
                .frame(height: min(max(size.height * 0.32, 200), 290))
                .scaleEffect(reduceMotion ? 1 : (hasAppeared ? 1 : 0.96))
                .opacity(hasAppeared ? 1 : 0)

                // A thin live map replaces the four-tile wall: the driver gets
                // positional context without paying for a full map screen.
                if hasCockpitRoute {
                    cockpitRouteBand
                        .frame(height: 96)
                        .transition(VeluraMotion.transition(.opacity.combined(with: .move(edge: .bottom)), reduceMotion: reduceMotion))
                }

                cockpitMetricStrip(
                    avgSpeed: avgSpeed,
                    topSpeed: displayedTopSpeed,
                    distance: displayedDistance,
                    duration: duration
                )
            }
            .padding(.vertical, 2)
            .animation(VeluraMotion.animation(VeluraMotion.content, reduceMotion: reduceMotion), value: hasCockpitRoute)
        }
    }

    // MARK: - 3. Navigation Cockpit

    private var cockpitMap: some View {
        Map(position: $cameraPosition, interactionModes: [.pan, .zoom, .rotate]) {
            UserAnnotation()

            // Active planned Apple Maps / MapKit directions route
            let plannedCoords = navigation.routeCoordinates
            if plannedCoords.count > 1 {
                MapPolyline(coordinates: plannedCoords)
                    .stroke(SpeedometerStyle.mint.opacity(0.92), lineWidth: 6)
            }

            if let dest = navigation.guidance {
                Annotation(dest.destinationName, coordinate: dest.destinationCoordinate, anchor: .center) {
                    Image(systemName: "flag.checkered")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(SpeedometerStyle.warning, in: Circle())
                        .overlay(Circle().stroke(.white, lineWidth: 2.5))
                        .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
                }
            }

            ForEach(routeSegments.indices, id: \.self) { index in
                let segment = routeSegments[index]
                if segment.count > 1 {
                    MapPolyline(coordinates: segment)
                        .stroke(SpeedometerStyle.accent, lineWidth: 4.5)
                }
            }

            if let start = model.routeCoordinates.first {
                Annotation("Start", coordinate: CLLocationCoordinate2D(latitude: start.latitude, longitude: start.longitude), anchor: .center) {
                    Circle()
                        .fill(SpeedometerStyle.mint)
                        .frame(width: 16, height: 16)
                        .overlay(Circle().stroke(.white, lineWidth: 2.5))
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
        .onMapCameraChange(frequency: .onEnd) { _ in
            if isProgrammaticCameraUpdate {
                isProgrammaticCameraUpdate = false
            } else {
                cameraMode = .manual
            }
        }
        .ignoresSafeArea()
        .accessibilityLabel("Navigation Cockpit live map")
    }

    private func navigationCockpitOverlay(isLandscape: Bool, now: Date) -> some View {
        let avgSpeed = model.averageSpeedKmh(at: now) * conversion
        let duration = model.elapsedTime(at: now)

        return VStack(spacing: 10) {
            if let guidance = navigation.guidance {
                inAppGuidanceBanner(guidance)
                    .transition(VeluraMotion.transition(.move(edge: .top).combined(with: .opacity), reduceMotion: reduceMotion))
            }

            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("\(Int(displayedSpeed.rounded()))")
                            .font(.system(size: isLandscape ? 54 : 60, weight: .bold).monospacedDigit())
                            .foregroundStyle(model.isOverspeedWarningActive ? SpeedometerStyle.warning : SpeedometerStyle.foreground)
                            .contentTransition(.numericText())
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Text(speedUnit)
                            .modifier(AdaptiveFont(size: 15, weight: .semibold))
                            .foregroundStyle(SpeedometerStyle.secondary)
                    }
                    Text("AVG \(Int(avgSpeed.rounded())) · MAX \(Int(displayedTopSpeed.rounded()))")
                        .modifier(AdaptiveFont(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(SpeedometerStyle.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .veluraGlassCard(
                    cornerRadius: VeluraTheme.Radius.card,
                    tint: model.isOverspeedWarningActive ? SpeedometerStyle.warning.opacity(0.18) : nil
                )

                Spacer(minLength: 8)

                VStack(spacing: 8) {
                    mapCameraButton(
                        symbol: "magnifyingglass",
                        isActive: navigation.guidance != nil,
                        label: "Search destination for in-app navigation"
                    ) {
                        navigation.searchQuery = savedDestination
                        showingNavigationSheet = true
                    }

                    mapCameraButton(
                        symbol: cameraMode == .followHeading ? "location.north.line.fill" : "location.fill",
                        isActive: cameraMode == .followHeading || cameraMode == .followUser,
                        label: cameraMode == .followHeading ? "Heading follow active" : "Follow location"
                    ) {
                        if cameraMode == .followHeading {
                            setMapCamera(.followUser)
                        } else {
                            setMapCamera(.followHeading)
                        }
                    }

                    mapCameraButton(
                        symbol: "map",
                        isActive: cameraMode == .overview,
                        label: "Route overview"
                    ) {
                        setMapCamera(.overview)
                    }
                    .disabled(model.routeCoordinates.isEmpty && navigation.routeCoordinates.isEmpty)
                    .opacity(model.routeCoordinates.isEmpty && navigation.routeCoordinates.isEmpty ? 0.45 : 1)
                }
            }

            Spacer(minLength: 0)

            if !isLandscape {
                HStack(spacing: 12) {
                    compactStripMetric(title: "DIST", value: String(format: "%.1f %@", displayedDistance, distanceUnit))
                    Rectangle().fill(SpeedometerStyle.foreground.opacity(0.14)).frame(width: 1, height: 28)
                    compactStripMetric(title: "TIME", value: cockpitDuration(duration))
                    Rectangle().fill(SpeedometerStyle.foreground.opacity(0.14)).frame(width: 1, height: 28)
                    if let guidance = navigation.guidance, !guidance.hasArrived {
                        compactStripMetric(
                            title: "ETA",
                            value: NavigationManeuverHelper.formattedETA(guidance.expectedTravelTime)
                        )
                    } else {
                        compactStripMetric(title: "MOVING", value: cockpitDuration(model.movingTime(at: now)))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .veluraGlassCard(cornerRadius: VeluraTheme.Radius.card)
            }
        }
    }

    private func inAppGuidanceBanner(_ guidance: ActiveRouteGuidance) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: VeluraTheme.Radius.control, style: .continuous)
                    .fill(SpeedometerStyle.mint.opacity(0.2))
                Image(systemName: guidance.nextManeuverSymbol)
                    .modifier(AdaptiveFont(size: 18, weight: .bold))
                    .foregroundStyle(SpeedometerStyle.mint)
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 2) {
                Text(guidance.currentInstruction)
                    .modifier(AdaptiveFont(size: 14, weight: .semibold))
                    .foregroundStyle(SpeedometerStyle.foreground)
                    .lineLimit(2)
                if guidance.hasArrived {
                    Text(guidance.destinationName)
                        .modifier(AdaptiveFont(size: 11, weight: .medium))
                        .foregroundStyle(SpeedometerStyle.mint)
                } else {
                    Text("\(NavigationManeuverHelper.formattedDistance(guidance.distanceToNextManeuverMeters, usesMiles: usesMiles)) · \(NavigationManeuverHelper.formattedDistance(guidance.remainingDistanceMeters, usesMiles: usesMiles)) left · \(NavigationManeuverHelper.formattedETA(guidance.expectedTravelTime))")
                        .modifier(AdaptiveFont(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(SpeedometerStyle.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            Button {
                withAnimation(VeluraMotion.animation(VeluraMotion.selection, reduceMotion: reduceMotion)) {
                    navigation.stopNavigation()
                }
            } label: {
                Image(systemName: "xmark")
                    .modifier(AdaptiveFont(size: 13, weight: .bold))
                    .foregroundStyle(SpeedometerStyle.secondary)
                    .frame(width: 44, height: 44)
                    .background(SpeedometerStyle.foreground.opacity(0.08), in: Circle())
            }
            .buttonStyle(VeluraGlassPressButtonStyle())
            .accessibilityLabel("End in-app navigation")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .veluraGlassCard(cornerRadius: VeluraTheme.Radius.card, tint: SpeedometerStyle.mint.opacity(0.12))
    }

    private func mapCameraButton(
        symbol: String,
        isActive: Bool,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .modifier(AdaptiveFont(size: 16, weight: .semibold))
                .foregroundStyle(isActive ? SpeedometerStyle.accentForeground : SpeedometerStyle.foreground)
                .frame(width: 46, height: 46)
                .background {
                    if isActive {
                        Circle().fill(SpeedometerStyle.accent)
                    }
                }
                .contentShape(Circle())
                .veluraGlassCircle(tint: isActive ? nil : .clear, interactive: true)
        }
        .buttonStyle(VeluraGlassPressButtonStyle())
        .accessibilityLabel(label)
    }

    private func setMapCamera(_ mode: DriveModeMapCameraMode) {
        cameraMode = mode
        isProgrammaticCameraUpdate = true
        withAnimation(VeluraMotion.animation(VeluraMotion.content, reduceMotion: reduceMotion)) {
            switch mode {
            case .followUser:
                cameraPosition = .userLocation(followsHeading: false, fallback: .automatic)
            case .followHeading:
                cameraPosition = .userLocation(followsHeading: true, fallback: .automatic)
            case .overview:
                if let rect = navigation.activeRoute?.polyline.boundingMapRect {
                    cameraPosition = .rect(rect.insetBy(dx: -rect.size.width * 0.2, dy: -rect.size.height * 0.2))
                } else {
                    cameraPosition = .region(routeRegion)
                }
            case .manual:
                break
            }
        }
    }

    // MARK: - Media Widget (Apple Music & Spotify)

    private var mediaWidgetBar: some View {
        HStack(spacing: 12) {
            Menu {
                ForEach(DriveMediaSource.allCases) { source in
                    Button {
                        media.source = source
                    } label: {
                        Label(
                            media.source == source ? "\(source.title) (Active)" : source.title,
                            systemImage: source.symbol
                        )
                    }
                }
                if media.source == .spotify {
                    Divider()
                    Button {
                        spotifyClientIDDraft = media.spotifyClientID
                        showingSpotifySetupSheet = true
                    } label: {
                        Label("Configure Spotify", systemImage: "gearshape")
                    }
                    Button {
                        media.openSpotifyApp()
                    } label: {
                        Label("Open Spotify app", systemImage: "arrow.up.right.square")
                    }
                }
            } label: {
                Group {
                    if let artwork = media.nowPlaying?.artworkImage {
                        Image(uiImage: artwork)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: VeluraTheme.Radius.control, style: .continuous)
                                .fill(mediaSourceColor.opacity(0.18))
                            Image(systemName: media.source.symbol)
                                .modifier(AdaptiveFont(size: 16, weight: .semibold))
                                .foregroundStyle(mediaSourceColor)
                        }
                    }
                }
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: VeluraTheme.Radius.control, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    Circle()
                        .fill(mediaSourceColor)
                        .frame(width: 10, height: 10)
                        .overlay(Circle().stroke(SpeedometerStyle.background, lineWidth: 1.5))
                        .padding(2)
                }
            }
            .accessibilityLabel("Switch music source, currently \(media.source.title)")

            VStack(alignment: .leading, spacing: 2) {
                switch media.availability {
                case .ready:
                    Text(media.nowPlaying?.title ?? media.source.title)
                        .modifier(AdaptiveFont(size: 13, weight: .semibold))
                        .foregroundStyle(SpeedometerStyle.foreground)
                        .lineLimit(1)
                    Text(media.spotifyStatusMessage ?? media.nowPlaying?.artist ?? media.source.title)
                        .modifier(AdaptiveFont(size: 11, weight: .medium))
                        .foregroundStyle(SpeedometerStyle.secondary)
                        .lineLimit(1)
                case .authorizationRequired:
                    Text("Apple Music")
                        .modifier(AdaptiveFont(size: 13, weight: .semibold))
                        .foregroundStyle(SpeedometerStyle.foreground)
                    Text("Tap Connect to control playback")
                        .modifier(AdaptiveFont(size: 11, weight: .medium))
                        .foregroundStyle(SpeedometerStyle.secondary)
                        .lineLimit(1)
                case .denied:
                    Text("Music access is off")
                        .modifier(AdaptiveFont(size: 13, weight: .semibold))
                        .foregroundStyle(SpeedometerStyle.foreground)
                    Text("Enable Media & Apple Music in Settings")
                        .modifier(AdaptiveFont(size: 11, weight: .medium))
                        .foregroundStyle(SpeedometerStyle.secondary)
                        .lineLimit(1)
                case .spotifySetupNeeded:
                    Text("Spotify")
                        .modifier(AdaptiveFont(size: 13, weight: .semibold))
                        .foregroundStyle(SpeedometerStyle.foreground)
                    Text(media.spotifyStatusMessage ?? "Connect Spotify for live controls")
                        .modifier(AdaptiveFont(size: 11, weight: .medium))
                        .foregroundStyle(SpeedometerStyle.secondary)
                        .lineLimit(1)
                case .empty:
                    Text("Nothing playing")
                        .modifier(AdaptiveFont(size: 13, weight: .semibold))
                        .foregroundStyle(SpeedometerStyle.foreground)
                    Text("Start playback in \(media.source.title)")
                        .modifier(AdaptiveFont(size: 11, weight: .medium))
                        .foregroundStyle(SpeedometerStyle.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            switch media.availability {
            case .ready:
                HStack(spacing: 2) {
                    mediaControlButton(symbol: "backward.fill", label: "Previous track") {
                        media.skipToPrevious()
                    }
                    mediaControlButton(
                        symbol: media.nowPlaying?.isPlaying == true ? "pause.fill" : "play.fill",
                        label: media.nowPlaying?.isPlaying == true ? "Pause music" : "Play music"
                    ) {
                        media.togglePlayPause()
                    }
                    mediaControlButton(symbol: "forward.fill", label: "Next track") {
                        media.skipToNext()
                    }
                }
            case .authorizationRequired:
                Button("Connect") {
                    media.requestAppleMusicAuthorization()
                }
                .modifier(AdaptiveFont(size: 12, weight: .semibold))
                .foregroundStyle(SpeedometerStyle.accentForeground)
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(SpeedometerStyle.accent, in: Capsule())
            case .denied:
                Button("Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                }
                .modifier(AdaptiveFont(size: 12, weight: .semibold))
                .foregroundStyle(SpeedometerStyle.accent)
                .padding(.horizontal, 12)
                .frame(minHeight: 36)
                .background(SpeedometerStyle.accent.opacity(0.14), in: Capsule())
            case .spotifySetupNeeded:
                HStack(spacing: 6) {
                    Button("Connect") {
                        spotifyClientIDDraft = media.spotifyClientID
                        if media.spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            showingSpotifySetupSheet = true
                        } else {
                            media.connectSpotify()
                        }
                    }
                    .modifier(AdaptiveFont(size: 12, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 36)
                    .background(mediaSourceColor, in: Capsule())

                    Button {
                        media.openSpotifyApp()
                    } label: {
                        Image(systemName: "arrow.up.right.square")
                            .modifier(AdaptiveFont(size: 14, weight: .semibold))
                            .foregroundStyle(SpeedometerStyle.foreground)
                            .frame(width: 44, height: 44)
                            .background(SpeedometerStyle.foreground.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(VeluraGlassPressButtonStyle())
                    .accessibilityLabel("Open Spotify")
                }
            case .empty:
                if media.source == .spotify {
                    Button("Open") {
                        media.openSpotifyApp()
                    }
                    .modifier(AdaptiveFont(size: 12, weight: .semibold))
                    .foregroundStyle(mediaSourceColor)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 36)
                    .background(mediaSourceColor.opacity(0.16), in: Capsule())
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .veluraContentCard(cornerRadius: VeluraTheme.Radius.card)
    }

    private var mediaSourceColor: Color {
        media.source == .spotify ? Color(red: 0.11, green: 0.84, blue: 0.38) : SpeedometerStyle.accent
    }

    private func mediaControlButton(symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .modifier(AdaptiveFont(size: 15, weight: .semibold))
                .foregroundStyle(SpeedometerStyle.foreground)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(VeluraGlassPressButtonStyle())
        .accessibilityLabel(label)
    }

    // MARK: - Bottom Action Controls

    private func bottomControlBar(isLandscape: Bool) -> some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(VeluraMotion.animation(VeluraMotion.morph, reduceMotion: reduceMotion)) {
                        if model.isSessionActive {
                            model.pauseSession()
                        } else {
                            model.startSession()
                        }
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: model.isSessionActive ? "pause.fill" : "play.fill")
                            .modifier(AdaptiveFont(size: 17, weight: .bold))
                            .contentTransition(.symbolEffect(.replace))
                        Text(model.isSessionActive ? "Pause" : (model.hasUnfinishedSession ? "Resume" : "Start drive"))
                            .modifier(AdaptiveFont(size: 16, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: isLandscape ? 50 : 56)
                }
                .buttonStyle(.glassProminent)
                .tint(SpeedometerStyle.deepAccent)
                .disabled(model.isDriveStorageLoading || model.isFinishingSession)

                if model.hasUnfinishedSession {
                    Button {
                        showingEndConfirmation = true
                    } label: {
                        Label("Finish", systemImage: "stop.fill")
                            .modifier(AdaptiveFont(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20)
                            .frame(minHeight: isLandscape ? 50 : 56)
                            .contentShape(Capsule())
                            .veluraGlassCapsule(
                                tint: SpeedometerStyle.warning.opacity(0.55),
                                interactive: true
                            )
                            .glassEffectID("cockpit-finish-action", in: cockpitActionsNamespace)
                    }
                    .buttonStyle(VeluraGlassPressButtonStyle())
                    .disabled(model.isFinishingSession)
                    .transition(VeluraMotion.transition(.scale(scale: 0.92).combined(with: .opacity), reduceMotion: reduceMotion))
                }
            }
        }
        .animation(VeluraMotion.animation(VeluraMotion.morph, reduceMotion: reduceMotion), value: model.hasUnfinishedSession)
    }

    // MARK: - In-App Navigation Search Sheet & Spotify Setup Sheet

    private var inAppNavigationSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(SpeedometerStyle.secondary)
                    TextField("Search address, place or city", text: $navigation.searchQuery)
                        .modifier(AdaptiveFont(size: 15, weight: .medium))
                        .submitLabel(.search)
                        .onSubmit {
                            navigation.search(near: model.currentCoordinate())
                        }
                    if navigation.isSearching || navigation.isCalculatingRoute {
                        ProgressView()
                    } else if !navigation.searchQuery.isEmpty {
                        Button("Search") {
                            navigation.search(near: model.currentCoordinate())
                        }
                        .modifier(AdaptiveFont(size: 13, weight: .semibold))
                        .foregroundStyle(SpeedometerStyle.accent)
                    }
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 48)
                .veluraGlassCard(cornerRadius: VeluraTheme.Radius.card)

                if let error = navigation.errorMessage {
                    Text(error)
                        .modifier(AdaptiveFont(size: 12, weight: .medium))
                        .foregroundStyle(SpeedometerStyle.warning)
                }

                if !navigation.searchResults.isEmpty {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 8) {
                            ForEach(navigation.searchResults) { item in
                                Button {
                                    startInAppNavigation(to: item)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "mappin.circle.fill")
                                            .modifier(AdaptiveFont(size: 20, weight: .semibold))
                                            .foregroundStyle(SpeedometerStyle.mint)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.name)
                                                .modifier(AdaptiveFont(size: 14, weight: .semibold))
                                                .foregroundStyle(SpeedometerStyle.foreground)
                                                .lineLimit(1)
                                            if !item.subtitle.isEmpty {
                                                Text(item.subtitle)
                                                    .modifier(AdaptiveFont(size: 11, weight: .medium))
                                                    .foregroundStyle(SpeedometerStyle.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer()
                                        Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                                            .modifier(AdaptiveFont(size: 14, weight: .semibold))
                                            .foregroundStyle(SpeedometerStyle.accent)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 11)
                                    .veluraContentCard(cornerRadius: VeluraTheme.Radius.card)
                                }
                                .buttonStyle(VeluraGlassPressButtonStyle())
                            }
                        }
                    }
                } else {
                    Text("Search any destination to calculate a driving route directly inside Velura with live Apple Maps routing, maneuver instructions, and ETA.")
                        .modifier(AdaptiveFont(size: 13, weight: .medium))
                        .foregroundStyle(SpeedometerStyle.secondary)
                    Spacer()
                }

                Button {
                    let query = navigation.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                    savedDestination = query
                    showingNavigationSheet = false
                    openAppleMaps(destination: query)
                } label: {
                    Label("Open in Apple Maps app instead", systemImage: "arrow.up.right.square")
                        .modifier(AdaptiveFont(size: 14, weight: .semibold))
                        .foregroundStyle(SpeedometerStyle.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 46)
                        .veluraGlassCapsule(interactive: true)
                }
                .buttonStyle(VeluraGlassPressButtonStyle())
            }
            .padding(20)
            .background(VeluraAmbientBackdrop(intensity: 0.14))
            .navigationTitle("In-App Navigation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { showingNavigationSheet = false }
                }
            }
        }
        .preferredColorScheme(appearance.preferredColorScheme)
        .onDisappear {
            navigation.cancelSearch()
        }
    }

    private var spotifySetupSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text("Velura ships without a Spotify Client ID — each user creates their own app in the Spotify Developer Dashboard. Playback controls need Spotify Premium.")
                    .modifier(AdaptiveFont(size: 13, weight: .medium))
                    .foregroundStyle(SpeedometerStyle.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 6) {
                    Text("SPOTIFY CLIENT ID")
                        .modifier(AdaptiveFont(size: 11, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(SpeedometerStyle.secondary)
                    TextField("Paste Client ID from Spotify Developer Dashboard", text: $spotifyClientIDDraft)
                        .modifier(AdaptiveFont(size: 14, weight: .medium, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 12)
                        .frame(minHeight: 46)
                        .veluraContentCard(cornerRadius: VeluraTheme.Radius.thumbnail)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("REDIRECT URI")
                        .modifier(AdaptiveFont(size: 11, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(SpeedometerStyle.secondary)
                    Text(DriveMediaController.spotifyRedirectURI)
                        .modifier(AdaptiveFont(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(SpeedometerStyle.accent)
                        .textSelection(.enabled)
                    Text("Add this exact URI to your Spotify app, and add your account under User Management while the app is in Development Mode.")
                        .modifier(AdaptiveFont(size: 11, weight: .medium))
                        .foregroundStyle(SpeedometerStyle.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let status = media.spotifyStatusMessage {
                    Text(status)
                        .modifier(AdaptiveFont(size: 12, weight: .medium))
                        .foregroundStyle(SpeedometerStyle.warning)
                }

                Button {
                    media.spotifyClientID = spotifyClientIDDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    showingSpotifySetupSheet = false
                    media.connectSpotify()
                } label: {
                    Label("Sign in with Spotify", systemImage: "dot.radiowaves.left.and.right")
                        .modifier(AdaptiveFont(size: 16, weight: .semibold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 50)
                        .background(Color(red: 0.11, green: 0.84, blue: 0.38), in: Capsule())
                }
                .buttonStyle(VeluraGlassPressButtonStyle())
                .disabled(spotifyClientIDDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if media.isSpotifyConnected {
                    Button(role: .destructive) {
                        media.disconnectSpotify()
                        showingSpotifySetupSheet = false
                    } label: {
                        Text("Disconnect Spotify")
                            .modifier(AdaptiveFont(size: 14, weight: .semibold))
                            .foregroundStyle(SpeedometerStyle.warning)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 44)
                            .veluraGlassCapsule(interactive: true)
                    }
                    .buttonStyle(VeluraGlassPressButtonStyle())
                }

                Spacer()
            }
            .padding(20)
            .background(VeluraAmbientBackdrop(intensity: 0.14))
            .navigationTitle("Spotify Setup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { showingSpotifySetupSheet = false }
                }
            }
        }
        .preferredColorScheme(appearance.preferredColorScheme)
    }

    private func startInAppNavigation(to destination: NavigationDestinationItem) {
        savedDestination = destination.name
        showingNavigationSheet = false
        withAnimation(VeluraMotion.animation(VeluraMotion.morph, reduceMotion: reduceMotion)) {
            layoutRawValue = DriveModeLayout.navigation.rawValue
        }
        navigation.startNavigation(to: destination, from: model.currentCoordinate())
        setMapCamera(.followHeading)
    }

    private func openAppleMaps(destination: String) {
        let trimmed = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        var components = URLComponents(string: "maps://")
        if !trimmed.isEmpty {
            components?.queryItems = [
                URLQueryItem(name: "daddr", value: trimmed),
                URLQueryItem(name: "dirflg", value: "d")
            ]
        }
        guard let url = components?.url else { return }
        openURL(url)
    }

    // MARK: - Helpers

    private var driveStateBanner: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(driveStateColor)
                .frame(width: 8, height: 8)
            Text(model.driveState.badgeTitle)
                .modifier(AdaptiveFont(size: 11, weight: .bold))
                .tracking(1)
                .foregroundStyle(SpeedometerStyle.foreground)
            Spacer()
            Text(model.gpsStatusDetail)
                .modifier(AdaptiveFont(size: 11, weight: .medium))
                .foregroundStyle(SpeedometerStyle.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .veluraContentCapsule()
    }

    private func cockpitMetricTile(title: String, value: String, accent: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .modifier(AdaptiveFont(size: 11, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(SpeedometerStyle.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(value)
                .modifier(AdaptiveFont(size: 20, weight: .semibold).monospacedDigit())
                .foregroundStyle(accent ?? SpeedometerStyle.foreground)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .veluraContentCard(cornerRadius: VeluraTheme.Radius.card)
        .accessibilityElement(children: .combine)
    }

    private func compactStripMetric(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .modifier(AdaptiveFont(size: 15, weight: .semibold).monospacedDigit())
                .foregroundStyle(SpeedometerStyle.foreground)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(title)
                .modifier(AdaptiveFont(size: 11, weight: .bold))
                .tracking(0.7)
                .foregroundStyle(SpeedometerStyle.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

private func cockpitDuration(_ duration: TimeInterval) -> String {
    let totalSeconds = max(0, Int(duration))
    let hours = totalSeconds / 3_600
    let minutes = (totalSeconds % 3_600) / 60
    let seconds = totalSeconds % 60
    if hours > 0 {
        return String(format: "%d:%02d:%02d", hours, minutes, seconds)
    }
    return String(format: "%02d:%02d", minutes, seconds)
}

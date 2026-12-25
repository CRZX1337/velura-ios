import CoreLocation
import Foundation
import UIKit

struct AccelerationAttempt: Codable, Equatable, Identifiable {
    let id: UUID
    let targetKmh: Int
    let duration: TimeInterval
    let date: Date

    init(id: UUID = UUID(), targetKmh: Int, duration: TimeInterval, date: Date) {
        self.id = id
        self.targetKmh = targetKmh
        self.duration = duration
        self.date = date
    }
}

struct AccelerationAttemptGroup: Identifiable {
    let targetKmh: Int
    let attempts: [AccelerationAttempt]

    var id: Int { targetKmh }
    var bestTime: TimeInterval? { attempts.map(\.duration).min() }
}

enum DriveSessionState: String, Equatable {
    case idle
    case active
    case paused
    case finishing

    var badgeTitle: String {
        switch self {
        case .idle: "READY"
        case .active: "DRIVING"
        case .paused: "PAUSED"
        case .finishing: "SAVING"
        }
    }
}

struct SpeedDisplaySmoother {
    private(set) var smoothedValue: Double = 0
    private var hasSample = false

    mutating func update(rawSpeedKmh: Double, alpha: Double = 0.35) -> Double {
        let clampedRaw = max(0, rawSpeedKmh)
        if clampedRaw < 1.0 {
            smoothedValue = 0
            hasSample = true
            return 0
        }
        guard hasSample else {
            smoothedValue = clampedRaw
            hasSample = true
            return smoothedValue
        }
        let delta = abs(clampedRaw - smoothedValue)
        let adaptiveAlpha = delta > 20 ? 0.65 : min(max(alpha, 0.1), 1.0)
        smoothedValue = smoothedValue + adaptiveAlpha * (clampedRaw - smoothedValue)
        return smoothedValue
    }

    mutating func reset() {
        smoothedValue = 0
        hasSample = false
    }
}

@MainActor
final class SpeedometerModel: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var speedKmh = 0.0
    @Published private(set) var displaySpeedKmh = 0.0
    @Published private(set) var topSpeedKmh = 0.0
    @Published private(set) var distanceKm = 0.0
    @Published private(set) var elapsedSeconds = 0.0
    @Published private(set) var movingSeconds = 0.0
    @Published private(set) var pausedSeconds = 0.0
    @Published private(set) var authorizationStatus: CLAuthorizationStatus
    @Published private(set) var horizontalAccuracy: CLLocationAccuracy = -1
    @Published private(set) var hasGPSFix = false
    @Published private(set) var lastValidGPSFixAt: Date?
    @Published private(set) var locationUpdateFailed = false
    @Published private(set) var gpsDataQualityIssue: GPSLocationIssue?
    @Published private(set) var accelerationInterruptedForGPS = false
    @Published private(set) var isOverspeedWarningActive = false
    @Published private(set) var isDriveStorageLoading = true
    @Published var drivePersistenceErrorMessage: String?
    @Published var showDriveRecoveryChoice = false
    @Published private(set) var accelerationPreset = 50
    @Published private(set) var customAccelerationTargetKmh = 80
    @Published private(set) var accelerationTargetKmh = 50.0
    @Published private(set) var accelerationResult: TimeInterval?
    @Published private(set) var bestAccelerationTime: TimeInterval?
    @Published private(set) var accelerationAttempts: [AccelerationAttempt] = []
    @Published private(set) var isNewAccelerationBest = false
    @Published var showLocationAlert = false

    private let locationManager = CLLocationManager()
    private let defaults = UserDefaults.standard
    private let accelerationAttemptsStorageKey = "speedometer.acceleration.attempts"
    private let gpsFixStaleAfter = GPSLocationFilter.freshnessWindow
    private let defaultLocationDistanceFilter: CLLocationDistance = 5
    private var gpsFreshnessTimer: Timer?
    private var session = DriveSessionMachine()
    private var accelerationTiming = AccelerationTimingMachine()
    private var previousLocation: CLLocation?
    private var lastValidLocation: CLLocation?
    private var lastValidLocationMonotonicAt: TimeInterval?
    @Published private(set) var routeCoordinates: [DriveRoutePoint] = []
    private var sessionStartedAt: Date?
    private var pausedStartedAt: Date?
    private var driveStartedAt: Date?
    private var driveID: UUID?
    private var lastProcessedLocationTimestamp: Date?
    private var routeSegmentIndex = 0
    private var interruptionGaps: [DriveInterruptionGap] = []
    private var pendingGapStartAt: Date?
    private let movingSpeedThresholdKmh = 3.0
    private var overspeedWarningEnabled = false
    private var overspeedThresholdKmh = 100.0
    private var keepScreenAwakeEnabled = true
    private var lastSnapshotWriteAt = Date.distantPast
    private var lifecycleObservers: [NSObjectProtocol] = []

    // Decoupled UI-publishing state so high-rate GPS fixes don't re-render SwiftUI every sample.
    private var rawSpeedKmh = 0.0
    private var rawTopSpeedKmh = 0.0
    private var rawDistanceKm = 0.0
    private var rawMovingSeconds = 0.0
    private var rawPausedSeconds = 0.0
    private var rawHorizontalAccuracy: CLLocationAccuracy = -1
    private var speedSmoother = SpeedDisplaySmoother()
    private let uiPublishInterval: TimeInterval = 0.25
    private var lastUIPublishAt = Date.distantPast
    private var pendingUIPublishTask: Task<Void, Never>?

    // MARK: - Session state

    /// True while a drive is actively recording GPS.
    var isSessionActive: Bool { session.isDriveActive }

    /// True whenever an unfinished drive draft exists (active, paused, saving, recovering).
    var hasUnfinishedSession: Bool { session.hasDriveDraft }

    var isFinishingSession: Bool { session.isFinishingDrive }

    /// True while a GPS-only acceleration test session is running.
    var isTestSessionActive: Bool { session.isTestSessionActive }

    /// GPS is streaming for either a drive or an acceleration test.
    private var isGPSStreaming: Bool { session.isGPSStreaming }

    var accelerationState: AccelerationTestState { accelerationTiming.state }
    var canBeginAccelerationRun: Bool { accelerationTiming.canBeginAccelerationRun }
    private var accelerationRunStartedAt: TimeInterval? { accelerationTiming.runStartedAt }

    /// Runs a lifecycle mutation and notifies SwiftUI only when the phase changed.
    @discardableResult
    private func withSession<T>(_ body: (inout DriveSessionMachine) -> T) -> T {
        let before = session.phase
        let result = body(&session)
        if session.phase != before {
            objectWillChange.send()
        }
        return result
    }

    /// Runs a timing mutation, republishes when its observable state changes,
    /// and keeps the location update cadence in sync with the run state.
    @discardableResult
    private func withAcceleration<T>(_ body: (inout AccelerationTimingMachine) -> T) -> T {
        let beforeState = accelerationTiming.state
        let beforeCanBegin = accelerationTiming.canBeginAccelerationRun
        let beforeStartedAt = accelerationTiming.runStartedAt
        let result = body(&accelerationTiming)
        if accelerationTiming.state != beforeState
            || accelerationTiming.canBeginAccelerationRun != beforeCanBegin
            || accelerationTiming.runStartedAt != beforeStartedAt {
            objectWillChange.send()
        }
        updateLocationUpdateFilter()
        return result
    }

    private func updateLocationUpdateFilter() {
        let highFrequency = accelerationTiming.state == .waitingForMovement
            || accelerationTiming.state == .timing
        let filter = highFrequency ? kCLDistanceFilterNone : defaultLocationDistanceFilter
        if locationManager.distanceFilter != filter {
            locationManager.distanceFilter = filter
        }
    }

    override init() {
        authorizationStatus = locationManager.authorizationStatus
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = defaultLocationDistanceFilter
        locationManager.activityType = .automotiveNavigation
        locationManager.pausesLocationUpdatesAutomatically = false
        if defaults.object(forKey: "speedometer.keepScreenAwake") != nil {
            keepScreenAwakeEnabled = defaults.bool(forKey: "speedometer.keepScreenAwake")
        }
        restoreAccelerationSettings()
        DriveHistoryStore.shared.whenLoaded { [weak self] in
            self?.restoreActiveDriveSnapshot()
        }
        observeAppLifecycle()
    }

    deinit {
        gpsFreshnessTimer?.invalidate()
        pendingUIPublishTask?.cancel()
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    var isGPSFixStale: Bool {
        guard isGPSStreaming, let lastValidGPSFixAt, !locationUpdateFailed else { return false }
        return !GPSLocationFilter.isFresh(lastAcceptedAt: lastValidGPSFixAt, now: .now)
    }

    private var hasCurrentGPSFix: Bool {
        guard isGPSStreaming,
              hasGPSFix,
              gpsDataQualityIssue == nil,
              let lastValidGPSFixAt else { return false }
        return GPSLocationFilter.isFresh(lastAcceptedAt: lastValidGPSFixAt, now: .now)
    }

    var isGPSReadingReliable: Bool { hasCurrentGPSFix }

    var gpsStatusTitle: String {
        if isDriveStorageLoading { return "RESTORING DRIVE DATA" }
        if hasCurrentGPSFix { return "GPS LOCKED" }
        switch authorizationStatus {
        case .denied, .restricted:
            return "LOCATION OFF"
        case .notDetermined:
            return "GPS STANDBY"
        case .authorizedAlways, .authorizedWhenInUse:
            if locationUpdateFailed { return "GPS UNAVAILABLE" }
            if let gpsDataQualityIssue { return gpsDataQualityIssue.title }
            if isGPSFixStale { return "GPS STALE" }
            return isGPSStreaming ? "SEARCHING FOR GPS" : "GPS READY"
        @unknown default:
            return "GPS STANDBY"
        }
    }

    var gpsStatusDetail: String {
        if isDriveStorageLoading { return "Restoring saved drive data" }
        if hasCurrentGPSFix { return "Accuracy ±\(Int(horizontalAccuracy.rounded())) m" }
        switch authorizationStatus {
        case .denied, .restricted:
            return "Allow location access in Settings"
        case .notDetermined:
            return "Start a session to connect GPS"
        case .authorizedAlways, .authorizedWhenInUse:
            if locationUpdateFailed { return "Location updates failed · retrying" }
            if let gpsDataQualityIssue { return gpsDataQualityIssue.detail }
            if isGPSFixStale { return "Last GPS fix is stale · searching" }
            return isGPSStreaming ? "Searching for a fresh GPS fix" : "Ready when you are"
        @unknown default:
            return "Waiting for location permission"
        }
    }

    var driveState: DriveSessionState {
        if isFinishingSession { return .finishing }
        if isSessionActive { return .active }
        if hasUnfinishedSession { return .paused }
        return .idle
    }

    func elapsedTime(at date: Date = .now) -> TimeInterval {
        elapsedSeconds + (sessionStartedAt.map { max(0, date.timeIntervalSince($0)) } ?? 0)
    }

    func pausedTime(at date: Date = .now) -> TimeInterval {
        rawPausedSeconds + (pausedStartedAt.map { max(0, date.timeIntervalSince($0)) } ?? 0)
    }

    func movingTime(at date: Date = .now) -> TimeInterval {
        min(rawMovingSeconds, elapsedTime(at: date))
    }

    func averageSpeedKmh(at date: Date = .now) -> Double {
        let elapsed = elapsedTime(at: date)
        guard elapsed > 0, rawDistanceKm > 0 else { return 0 }
        return rawDistanceKm / (elapsed / 3_600)
    }

    func averageMovingSpeedKmh(at date: Date = .now) -> Double {
        let moving = movingTime(at: date)
        guard moving > 0, rawDistanceKm > 0 else { return 0 }
        return rawDistanceKm / (moving / 3_600)
    }

    func currentCoordinate() -> CLLocationCoordinate2D? {
        if let loc = lastValidLocation, CLLocationCoordinate2DIsValid(loc.coordinate) {
            return loc.coordinate
        }
        if let last = routeCoordinates.last {
            return CLLocationCoordinate2D(latitude: last.latitude, longitude: last.longitude)
        }
        return nil
    }

    func refreshLiveActivity() {
        updateDriveLiveActivity()
    }

    private func liveActivityState(at date: Date = .now, ended: Bool = false) -> VeluraDriveActivityAttributes.ContentState {
        let gpsFreshness: VeluraDriveActivityAttributes.ContentState.GPSFreshness
        if authorizationStatus == .denied || authorizationStatus == .restricted || locationUpdateFailed {
            gpsFreshness = .unavailable
        } else if gpsDataQualityIssue == .inaccurate || gpsDataQualityIssue == .implausible {
            gpsFreshness = .unreliable
        } else if gpsDataQualityIssue == .stale {
            gpsFreshness = .stale
        } else if hasCurrentGPSFix {
            gpsFreshness = .good
        } else if lastValidGPSFixAt != nil {
            gpsFreshness = .stale
        } else if hasUnfinishedSession && !isSessionActive {
            gpsFreshness = .unavailable
        } else {
            gpsFreshness = .searching
        }

        return VeluraDriveActivityAttributes.ContentState(
            speedKmh: rawSpeedKmh,
            elapsedSeconds: elapsedTime(at: date),
            distanceKm: rawDistanceKm,
            topSpeedKmh: rawTopSpeedKmh,
            gpsFreshness: gpsFreshness,
            updatedAt: date,
            isRunning: isSessionActive && !ended,
            isEnded: ended,
            usesMiles: defaults.bool(forKey: "speedometer.usesMiles"),
            themeRawValue: AppAppearance.shared.theme.rawValue,
            appearanceModeRawValue: AppAppearance.shared.appearanceMode.rawValue,
            dialStyleRawValue: AppAppearance.shared.dialStyle.rawValue,
            displayScaleRawValue: defaults.string(forKey: "speedometer.dashboard.displayScale") ?? DashboardDisplayScale.standard.rawValue,
            dialMaximum: liveActivityDialMaximum
        )
    }

    private var liveActivityDialMaximum: Double {
        let selectedRange = defaults.object(forKey: "speedometer.selectedRange") as? Int ?? 100
        let maximum = selectedRange == -1
            ? (defaults.object(forKey: "speedometer.customRange") as? Int ?? 160)
            : selectedRange
        return Double(max(1, maximum))
    }

    private func updateDriveLiveActivity(at date: Date = .now, allowRequest: Bool = true) {
        guard hasUnfinishedSession, let driveID, let driveStartedAt else { return }
        let state = liveActivityState(at: date)
        DriveLiveActivityController.shared.startOrUpdate(
            driveID: driveID,
            startedAt: driveStartedAt,
            state: state,
            allowRequest: allowRequest
        )
    }

    private func endDriveLiveActivity(at date: Date) {
        guard let driveID, hasUnfinishedSession else { return }
        DriveLiveActivityController.shared.end(driveID: driveID, state: liveActivityState(at: date, ended: true))
    }

    var driveRecoveryMessage: String {
        let checkpoint = (pendingGapStartAt ?? driveStartedAt ?? .now)
            .formatted(date: .abbreviated, time: .shortened)
        return "Velura found an unfinished drive. Last saved checkpoint: \(checkpoint). No new location data has been recorded since. Resume to continue in a separate route segment, or end the drive to save only its recorded portion; missing time, speed, distance, and route points will not be estimated."
    }

    var accelerationStatusTitle: String {
        switch accelerationState {
        case .ready:
            if accelerationInterruptedForGPS { return "GPS INTERRUPTED" }
            if isGPSStreaming && !hasCurrentGPSFix { return gpsStatusTitle }
            if authorizationStatus == .denied || authorizationStatus == .restricted { return gpsStatusTitle }
            return "READY"
        case .waitingForMovement:
            if !isGPSStreaming || !hasCurrentGPSFix { return gpsStatusTitle }
            return canBeginAccelerationRun ? "ARMED" : "WAIT FOR STOP"
        case .timing:
            return "TIMING"
        case .completed:
            return isNewAccelerationBest ? "NEW BEST" : "COMPLETE"
        }
    }

    func accelerationStatusDetail(target: Int, unit: String) -> String {
        switch accelerationState {
        case .ready:
            if accelerationInterruptedForGPS {
                return "GPS was lost; wait for a fresh fix and arm again"
            }
            if (isGPSStreaming && !hasCurrentGPSFix) || authorizationStatus == .denied || authorizationStatus == .restricted {
                return gpsStatusDetail
            }
            return "Start from a standstill to begin timing"
        case .waitingForMovement:
            if !isGPSStreaming || !hasCurrentGPSFix {
                return gpsStatusDetail == "Allow location access in Settings"
                    ? "Allow location access to measure your launch"
                    : gpsStatusDetail
            }
            return canBeginAccelerationRun
                ? "Accelerate to \(target) \(unit) to start timing"
                : "Come to a full stop to arm the timer"
        case .timing:
            return "Accelerate to \(target) \(unit)"
        case .completed:
            return isNewAccelerationBest ? "Target reached · new best saved" : "Target reached · run saved"
        }
    }

    var accelerationPrimaryActionTitle: String {
        switch accelerationState {
        case .ready: "Arm test"
        case .waitingForMovement: "Waiting for launch"
        case .timing: "Timing run"
        case .completed: "Try again"
        }
    }

    var accelerationPrimaryActionSymbol: String {
        switch accelerationState {
        case .ready: "play.fill"
        case .waitingForMovement: "hourglass"
        case .timing: "speedometer"
        case .completed: "arrow.counterclockwise"
        }
    }

    var isAccelerationPrimaryActionEnabled: Bool {
        accelerationState != .waitingForMovement && accelerationState != .timing
    }

    func configureOverspeedWarning(enabled: Bool, thresholdKmh: Double) {
        overspeedWarningEnabled = enabled
        overspeedThresholdKmh = max(1, thresholdKmh)
        updateOverspeedWarning(triggerHaptic: false)
    }

    func configureKeepScreenAwake(_ enabled: Bool) {
        keepScreenAwakeEnabled = enabled
        updateIdleTimerState()
    }

    private func updateIdleTimerState() {
        let shouldKeepAwake = isGPSStreaming
            && keepScreenAwakeEnabled
            && UIApplication.shared.applicationState == .active
        if UIApplication.shared.isIdleTimerDisabled != shouldKeepAwake {
            UIApplication.shared.isIdleTimerDisabled = shouldKeepAwake
        }
    }

    private func scheduleUIMetricsPublish(immediate: Bool = false) {
        if immediate {
            pendingUIPublishTask?.cancel()
            pendingUIPublishTask = nil
            flushUIMetricsToPublishedState()
            return
        }

        let elapsedSinceLastPublish = Date().timeIntervalSince(lastUIPublishAt)
        if elapsedSinceLastPublish >= uiPublishInterval {
            pendingUIPublishTask?.cancel()
            pendingUIPublishTask = nil
            flushUIMetricsToPublishedState()
        } else if pendingUIPublishTask == nil {
            let delay = max(0.01, uiPublishInterval - elapsedSinceLastPublish)
            pendingUIPublishTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.pendingUIPublishTask = nil
                self?.flushUIMetricsToPublishedState()
            }
        }
    }

    private func flushUIMetricsToPublishedState() {
        lastUIPublishAt = Date()
        if speedKmh != rawSpeedKmh {
            speedKmh = rawSpeedKmh
        }
        let smoothed = speedSmoother.smoothedValue
        if displaySpeedKmh != smoothed {
            displaySpeedKmh = smoothed
        }
        if topSpeedKmh != rawTopSpeedKmh {
            topSpeedKmh = rawTopSpeedKmh
        }
        if distanceKm != rawDistanceKm {
            distanceKm = rawDistanceKm
        }
        if movingSeconds != rawMovingSeconds {
            movingSeconds = rawMovingSeconds
        }
        if pausedSeconds != rawPausedSeconds {
            pausedSeconds = rawPausedSeconds
        }
        if horizontalAccuracy != rawHorizontalAccuracy {
            horizontalAccuracy = rawHorizontalAccuracy
        }
    }

    private func resetDisplayedSpeedImmediate() {
        rawSpeedKmh = 0
        speedSmoother.reset()
        pendingUIPublishTask?.cancel()
        pendingUIPublishTask = nil
        lastUIPublishAt = Date()
        speedKmh = 0
        displaySpeedKmh = 0
    }

    func requestLocationAuthorization() {
        guard locationManager.authorizationStatus == .notDetermined else {
            authorizationStatus = locationManager.authorizationStatus
            return
        }
        locationManager.requestWhenInUseAuthorization()
    }

    func refreshLocationAuthorizationStatus() {
        authorizationStatus = locationManager.authorizationStatus
    }

    func startSession() {
        guard !isDriveStorageLoading, !isFinishingSession else { return }
        handleStartRequest(session.requestStart(.drive))
    }

    func resumeRecoveredDrive() {
        guard hasUnfinishedSession else {
            showDriveRecoveryChoice = false
            return
        }
        withSession { $0.leaveRecoveryForResume() }
        showDriveRecoveryChoice = false
        startSession()
    }

    private func handleStartRequest(_ decision: SessionRequestDecision) {
        switch decision {
        case .ignore:
            return
        case .chooseRecovery:
            showDriveRecoveryChoice = true
        case .proceed(let origin):
            switch locationManager.authorizationStatus {
            case .notDetermined:
                withSession { $0.waitForAuthorization(origin) }
                locationManager.requestWhenInUseAuthorization()
            case .denied, .restricted:
                resetAccelerationTest()
                showLocationAlert = true
            case .authorizedAlways, .authorizedWhenInUse:
                beginSession(origin: origin)
            @unknown default:
                resetAccelerationTest()
                showLocationAlert = true
            }
        }
    }

    static let accelerationPresetValuesKmh: [Int] = [20, 50, 100, 200, 97, 161]
    private static let kilometersPerHourPerMile = 1.609344

    /// Presets keep their legacy storage keys, but imperial presets resolve to
    /// the exact km/h equivalent of 60 and 100 mph instead of rounded stand-ins.
    static func accelerationTargetKmh(forPreset preset: Int) -> Double {
        switch preset {
        case 97: return 60 * kilometersPerHourPerMile
        case 161: return 100 * kilometersPerHourPerMile
        default: return Double(preset)
        }
    }

    func selectAccelerationPreset(_ preset: Int) {
        guard Self.accelerationPresetValuesKmh.contains(preset) else { return }
        accelerationPreset = preset
        accelerationTargetKmh = Self.accelerationTargetKmh(forPreset: preset)
        defaults.set(preset, forKey: "speedometer.acceleration.preset")
        resetAccelerationTest()
        loadBestAccelerationTime()
    }

    func selectCustomAccelerationTarget(_ targetKmh: Double) {
        let target = min(max(Int((targetKmh / 5).rounded()) * 5, 20), 240)
        customAccelerationTargetKmh = target
        accelerationPreset = -1
        accelerationTargetKmh = Double(target)
        defaults.set(-1, forKey: "speedometer.acceleration.preset")
        defaults.set(target, forKey: "speedometer.acceleration.customTarget")
        resetAccelerationTest()
        loadBestAccelerationTime()
    }

    func startAccelerationTest() {
        guard !isDriveStorageLoading, !isFinishingSession else { return }
        if session.isRecoveringDrive {
            showDriveRecoveryChoice = true
            return
        }
        switch session.phase {
        case .idle, .active(_), .authorizing(_, _):
            break
        case .paused, .finishing, .recovering:
            return
        }
        guard accelerationState != .waitingForMovement && accelerationState != .timing else { return }
        accelerationResult = nil
        isNewAccelerationBest = false
        accelerationInterruptedForGPS = false
        let referenceSample: AccelerationSample? = {
            guard hasCurrentGPSFix,
                  let lastValidLocation,
                  let lastValidLocationMonotonicAt,
                  ProcessInfo.processInfo.systemUptime - lastValidLocationMonotonicAt
                    <= accelerationTiming.configuration.maximumSampleGap else { return nil }
            return AccelerationSample(
                timestamp: lastValidLocationMonotonicAt,
                speedKmh: rawSpeedKmh,
                speedAccuracyMetersPerSecond: lastValidLocation.speedAccuracy
            )
        }()
        withAcceleration {
            $0.arm(targetKmh: accelerationTargetKmh, referenceSample: referenceSample)
        }

        // An acceleration test never owns a drive record. From idle it starts a
        // GPS-only test session; alongside an active drive it only borrows samples.
        if case .idle = session.phase {
            handleStartRequest(session.requestStart(.accelerationTest))
        }
    }

    func resetAccelerationTest() {
        withAcceleration { $0.reset() }
        accelerationResult = nil
        isNewAccelerationBest = false
        accelerationInterruptedForGPS = false
    }

    /// Ends the acceleration-test UI session. Test-only GPS is stopped and
    /// discarded; an active or paused drive is left untouched.
    func endAccelerationTest() {
        resetAccelerationTest()
        switch session.phase {
        case .authorizing(let origin, _) where origin == .accelerationTest:
            withSession { $0.reset() }
        case .active(.accelerationTest):
            resetSession()
        default:
            break
        }
    }

    func accelerationElapsedNow() -> TimeInterval {
        accelerationElapsed(atMonotonic: ProcessInfo.processInfo.systemUptime)
    }

    func accelerationElapsed(atMonotonic monotonicNow: TimeInterval) -> TimeInterval {
        if accelerationState == .timing, let accelerationRunStartedAt {
            return max(0, monotonicNow - accelerationRunStartedAt)
        }
        return accelerationResult ?? 0
    }

    var accelerationAttemptGroups: [AccelerationAttemptGroup] {
        let groupedAttempts = Dictionary(grouping: accelerationAttempts, by: \.targetKmh)
        return groupedAttempts.map { entry in
            AccelerationAttemptGroup(
                targetKmh: entry.key,
                attempts: entry.value.sorted { $0.date > $1.date }
            )
        }
        .sorted { $0.targetKmh < $1.targetKmh }
    }

    func deleteAccelerationAttempt(_ id: UUID) {
        guard let attempt = accelerationAttempts.first(where: { $0.id == id }) else { return }
        accelerationAttempts.removeAll { $0.id == id }
        persistAccelerationAttempts()

        let targetKey = Self.accelerationBestKeyPrefix + "\(attempt.targetKmh)"
        let remainingBest = accelerationAttempts
            .filter { $0.targetKmh == attempt.targetKmh }
            .map(\.duration)
            .min()
        if let remainingBest {
            defaults.set(remainingBest, forKey: targetKey)
        } else {
            defaults.removeObject(forKey: targetKey)
        }

        if Int(accelerationTargetKmh.rounded()) == attempt.targetKmh {
            bestAccelerationTime = remainingBest
        }
    }

    func pauseSession() {
        guard session.isDriveActive else { return }
        let pausedAt = Date()
        if let sessionStartedAt {
            elapsedSeconds += max(0, pausedAt.timeIntervalSince(sessionStartedAt))
        }
        sessionStartedAt = nil
        pausedStartedAt = pausedAt
        pendingGapStartAt = pendingGapStartAt ?? lastProcessedLocationTimestamp ?? pausedAt
        withSession { $0.pauseDrive() }
        updateIdleTimerState()
        stopGPSFreshnessMonitoring()
        hasGPSFix = false
        lastValidGPSFixAt = nil
        locationUpdateFailed = false
        gpsDataQualityIssue = nil
        resetDisplayedSpeedImmediate()
        flushUIMetricsToPublishedState()
        updateOverspeedWarning(triggerHaptic: false)
        previousLocation = nil
        updateDriveLiveActivity()
        if accelerationState == .waitingForMovement || accelerationState == .timing {
            interruptAccelerationTestForGPSIssue()
        }
        configureBackgroundLocationUpdates(active: false)
        locationManager.stopUpdatingLocation()
        persistActiveDrive(force: true)
    }

    func finishSession() {
        guard hasUnfinishedSession, !isFinishingSession else { return }
        let finishedAt = Date()
        if let pausedStartedAt {
            rawPausedSeconds += max(0, finishedAt.timeIntervalSince(pausedStartedAt))
            self.pausedStartedAt = nil
        }
        if isSessionActive {
            if let sessionStartedAt {
                elapsedSeconds += max(0, finishedAt.timeIntervalSince(sessionStartedAt))
            }
            sessionStartedAt = nil
            withSession { $0.pauseDrive() }
            updateIdleTimerState()
            stopGPSFreshnessMonitoring()
            hasGPSFix = false
            lastValidGPSFixAt = nil
            resetDisplayedSpeedImmediate()
            flushUIMetricsToPublishedState()
            previousLocation = nil
            configureBackgroundLocationUpdates(active: false)
            locationManager.stopUpdatingLocation()
            if accelerationState == .waitingForMovement || accelerationState == .timing {
                interruptAccelerationTestForGPSIssue()
            }
            updateOverspeedWarning(triggerHaptic: false)
        }

        if let lastValidLocation {
            recordRoutePoint(lastValidLocation, force: true)
        }
        completePendingGap(at: finishedAt)
        let duration = elapsedTime(at: finishedAt)
        guard duration > 0 else {
            endDriveLiveActivity(at: finishedAt)
            clearSessionState()
            return
        }

        let recordedMoving = min(rawMovingSeconds, duration)
        let recordedPaused = rawPausedSeconds > 0 ? rawPausedSeconds : nil
        let drive = DriveRecord(
            id: driveID ?? UUID(),
            date: driveStartedAt ?? finishedAt,
            duration: duration,
            movingDuration: recordedMoving > 0 ? recordedMoving : nil,
            pausedDuration: recordedPaused,
            distanceKm: rawDistanceKm,
            topSpeedKmh: rawTopSpeedKmh,
            routeCoordinates: routeCoordinates.count >= 2 ? routeCoordinates : [],
            interruptionGaps: interruptionGaps
        )
        guard withSession({ $0.beginFinishingDrive() }) else { return }
        updateDriveLiveActivity(at: finishedAt, allowRequest: false)
        persistActiveDrive(force: true)
        DriveHistoryStore.shared.add(drive) { [weak self] errorMessage in
            guard let self, self.hasUnfinishedSession else { return }
            if let errorMessage {
                self.withSession { $0.failFinishingDrive() }
                self.drivePersistenceErrorMessage = "Completed drive couldn't be saved. \(errorMessage)"
                return
            }
            self.endDriveLiveActivity(at: finishedAt)
            self.clearSessionState()
        }
    }

    func resetSession() {
        guard !isFinishingSession else { return }
        if hasUnfinishedSession {
            endDriveLiveActivity(at: .now)
        }
        clearSessionState()
    }

    private func clearSessionState() {
        let hadDriveDraft = hasUnfinishedSession
        if isGPSStreaming {
            configureBackgroundLocationUpdates(active: false)
            locationManager.stopUpdatingLocation()
        }
        withSession { $0.reset() }
        updateIdleTimerState()
        stopGPSFreshnessMonitoring()
        showDriveRecoveryChoice = false
        lastSnapshotWriteAt = .distantPast
        driveID = nil
        lastProcessedLocationTimestamp = nil
        routeSegmentIndex = 0
        interruptionGaps.removeAll()
        pendingGapStartAt = nil
        if hadDriveDraft {
            ActiveDriveStore.shared.clear { [weak self] errorMessage in
                guard let errorMessage else { return }
                self?.drivePersistenceErrorMessage = "Active drive data couldn't be cleared. \(errorMessage)"
            }
        }
        if accelerationState == .waitingForMovement || accelerationState == .timing {
            resetAccelerationTest()
        }
        accelerationInterruptedForGPS = false
        sessionStartedAt = nil
        pausedStartedAt = nil
        driveStartedAt = nil
        previousLocation = nil
        lastValidLocation = nil
        lastValidLocationMonotonicAt = nil
        routeCoordinates.removeAll()
        rawSpeedKmh = 0
        rawTopSpeedKmh = 0
        rawDistanceKm = 0
        rawMovingSeconds = 0
        rawPausedSeconds = 0
        rawHorizontalAccuracy = -1
        speedSmoother.reset()
        pendingUIPublishTask?.cancel()
        pendingUIPublishTask = nil
        speedKmh = 0
        displaySpeedKmh = 0
        topSpeedKmh = 0
        distanceKm = 0
        elapsedSeconds = 0
        movingSeconds = 0
        pausedSeconds = 0
        horizontalAccuracy = -1
        hasGPSFix = false
        lastValidGPSFixAt = nil
        locationUpdateFailed = false
        gpsDataQualityIssue = nil
        updateOverspeedWarning(triggerHaptic: false)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorizationStatus = manager.authorizationStatus
        if authorizationStatus == .denied || authorizationStatus == .restricted {
            hasGPSFix = false
            lastValidGPSFixAt = nil
            locationUpdateFailed = false
            gpsDataQualityIssue = nil
            resetDisplayedSpeedImmediate()
            previousLocation = nil
            interruptAccelerationTestForGPSIssue()

            switch session.phase {
            case .active(.drive):
                let interruptionAt = Date()
                if let sessionStartedAt {
                    elapsedSeconds += max(0, interruptionAt.timeIntervalSince(sessionStartedAt))
                }
                sessionStartedAt = nil
                withSession { $0.interruptActiveDrive() }
                updateIdleTimerState()
                stopGPSFreshnessMonitoring()
                pendingGapStartAt = pendingGapStartAt ?? lastProcessedLocationTimestamp ?? interruptionAt
                configureBackgroundLocationUpdates(active: false)
                locationManager.stopUpdatingLocation()
                persistActiveDrive(force: true)
                updateDriveLiveActivity(at: interruptionAt)
                showLocationAlert = true
            case .active(.accelerationTest):
                resetSession()
                showLocationAlert = true
            default:
                break
            }
            updateOverspeedWarning(triggerHaptic: false)
        }
        if let origin = session.authorizationOrigin {
            switch authorizationStatus {
            case .authorizedAlways, .authorizedWhenInUse:
                beginSession(origin: origin)
            case .denied, .restricted:
                withSession { $0.authorizationDenied() }
                resetAccelerationTest()
                showLocationAlert = true
            default:
                break
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard isGPSStreaming else { return }
        let isDriveRecording = session.isDriveActive
        let receivedAt = Date()
        var receivedValidLocation = false
        var wasFirstFix = !hasGPSFix
        let filter = GPSLocationFilter()
        let sortedLocations = locations.sorted(by: { $0.timestamp < $1.timestamp })
        let sampleMonotonicTimes = AccelerationTimingClock.sampleTimes(
            locationTimestamps: sortedLocations.map(\.timestamp),
            callbackMonotonic: ProcessInfo.processInfo.systemUptime
        )

        for (index, location) in sortedLocations.enumerated() {
            guard lastProcessedLocationTimestamp.map({ location.timestamp > $0 }) ?? true else { continue }
            let sampleMonotonicTime = sampleMonotonicTimes[index]

            if let issue = filter.issue(for: location, receivedAt: receivedAt, previousLocation: previousLocation) {
                rejectGPSLocationSample(issue, at: receivedAt)
                continue
            }

            if isDriveRecording {
                if pendingGapStartAt == nil,
                   let previousLocation,
                   location.timestamp.timeIntervalSince(previousLocation.timestamp) > gpsFixStaleAfter {
                    pendingGapStartAt = lastProcessedLocationTimestamp ?? previousLocation.timestamp
                }
                if pendingGapStartAt != nil {
                    completePendingGap(at: location.timestamp)
                }
            }
            lastProcessedLocationTimestamp = location.timestamp
            receivedValidLocation = true

            rawHorizontalAccuracy = location.horizontalAccuracy
            if !hasGPSFix { hasGPSFix = true }
            lastValidGPSFixAt = receivedAt
            if locationUpdateFailed { locationUpdateFailed = false }
            if gpsDataQualityIssue != nil { gpsDataQualityIssue = nil }
            lastValidLocation = location
            lastValidLocationMonotonicAt = sampleMonotonicTime
            if isDriveRecording {
                recordRoutePoint(location)
            }

            let measuredSpeed: Double
            if location.speed >= 0 {
                let kmh = location.speed * 3.6
                measuredSpeed = kmh < 1.0 ? 0 : kmh
            } else {
                measuredSpeed = 0
            }
            rawSpeedKmh = measuredSpeed
            _ = speedSmoother.update(rawSpeedKmh: measuredSpeed)
            if isDriveRecording {
                rawTopSpeedKmh = max(rawTopSpeedKmh, measuredSpeed)
            }
            updateAccelerationTest(
                speedKmh: measuredSpeed,
                speedAccuracy: location.speedAccuracy,
                atMonotonic: sampleMonotonicTime
            )
            updateOverspeedWarning(triggerHaptic: true)

            if isDriveRecording, let previousLocation {
                let distance = location.distance(from: previousLocation)
                let timeDelta = location.timestamp.timeIntervalSince(previousLocation.timestamp)
                if timeDelta > 0 && timeDelta <= gpsFixStaleAfter {
                    rawDistanceKm += distance / 1_000
                    let segmentImpliedSpeedKmh = (distance / timeDelta) * 3.6
                    if measuredSpeed >= movingSpeedThresholdKmh || segmentImpliedSpeedKmh >= movingSpeedThresholdKmh {
                        rawMovingSeconds += timeDelta
                    }
                }
            }
            previousLocation = location
        }

        if receivedValidLocation {
            let shouldPublishImmediately = wasFirstFix
                || accelerationState == .timing
                || accelerationState == .waitingForMovement
            scheduleUIMetricsPublish(immediate: shouldPublishImmediately)
            wasFirstFix = false
            startGPSFreshnessMonitoring()
            if isDriveRecording {
                persistActiveDrive(force: false)
                updateDriveLiveActivity(at: receivedAt)
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        authorizationStatus = manager.authorizationStatus
        hasGPSFix = false
        resetDisplayedSpeedImmediate()
        previousLocation = nil
        locationUpdateFailed = authorizationStatus != .denied && authorizationStatus != .restricted
        interruptAccelerationTestForGPSIssue()
        if isSessionActive {
            pendingGapStartAt = pendingGapStartAt ?? lastProcessedLocationTimestamp ?? Date()
            persistActiveDrive(force: true)
        }
        updateDriveLiveActivity()
        updateOverspeedWarning(triggerHaptic: false)
    }

    private func rejectGPSLocationSample(_ issue: GPSLocationIssue, at date: Date) {
        if let lastValidGPSFixAt,
           date.timeIntervalSince(lastValidGPSFixAt) > gpsFixStaleAfter {
            expireGPSFix(at: date)
        }
        gpsDataQualityIssue = issue
        interruptAccelerationTestForGPSIssue()
        updateOverspeedWarning(triggerHaptic: false)
        persistActiveDrive(force: true)
        updateDriveLiveActivity(at: date)
    }

    private func updateOverspeedWarning(triggerHaptic: Bool) {
        let shouldWarn = isGPSStreaming && hasCurrentGPSFix && overspeedWarningEnabled && rawSpeedKmh >= overspeedThresholdKmh
        guard shouldWarn != isOverspeedWarningActive else { return }
        isOverspeedWarningActive = shouldWarn
        if shouldWarn && triggerHaptic {
            let feedback = UINotificationFeedbackGenerator()
            feedback.prepare()
            feedback.notificationOccurred(.warning)
        }
    }

    private func startGPSFreshnessMonitoring() {
        stopGPSFreshnessMonitoring()
        guard isGPSStreaming, let lastValidGPSFixAt else { return }
        let expiresAt = lastValidGPSFixAt.addingTimeInterval(gpsFixStaleAfter)
        let delay = max(0.01, expiresAt.timeIntervalSinceNow)
        gpsFreshnessTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshGPSFreshness()
            }
        }
    }

    private func stopGPSFreshnessMonitoring() {
        gpsFreshnessTimer?.invalidate()
        gpsFreshnessTimer = nil
    }

    private func refreshGPSFreshness() {
        guard isGPSStreaming,
              hasGPSFix,
              let lastValidGPSFixAt else {
            stopGPSFreshnessMonitoring()
            return
        }
        let now = Date()
        guard now.timeIntervalSince(lastValidGPSFixAt) > gpsFixStaleAfter else {
            startGPSFreshnessMonitoring()
            return
        }
        expireGPSFix(at: now)
    }

    private func expireGPSFix(at date: Date) {
        guard isGPSStreaming, hasGPSFix else { return }
        stopGPSFreshnessMonitoring()
        hasGPSFix = false
        resetDisplayedSpeedImmediate()
        gpsDataQualityIssue = nil
        if session.isDriveActive {
            pendingGapStartAt = pendingGapStartAt
                ?? lastProcessedLocationTimestamp
                ?? lastValidGPSFixAt
                ?? date
        }
        previousLocation = nil
        interruptAccelerationTestForGPSIssue()
        persistActiveDrive(force: true)
        updateDriveLiveActivity(at: date)
        updateOverspeedWarning(triggerHaptic: false)
    }

    private func interruptAccelerationTestForGPSIssue() {
        guard accelerationState == .waitingForMovement || accelerationState == .timing else { return }
        withAcceleration { $0.interrupt() }
        accelerationResult = nil
        isNewAccelerationBest = false
        accelerationInterruptedForGPS = true
    }

    private func beginSession(origin: SessionOrigin) {
        guard let outcome = withSession({ $0.begin(origin) }) else { return }
        switch origin {
        case .drive:
            beginDriveSession(isResuming: outcome == .resumedDrive)
        case .accelerationTest:
            beginTestSession()
        }
    }

    private func resetGPSBeforeSessionStart() {
        hasGPSFix = false
        lastValidGPSFixAt = nil
        locationUpdateFailed = false
        gpsDataQualityIssue = nil
        rawHorizontalAccuracy = -1
        horizontalAccuracy = -1
        resetDisplayedSpeedImmediate()
        previousLocation = nil
        lastValidLocationMonotonicAt = nil
        stopGPSFreshnessMonitoring()
    }

    private func beginDriveSession(isResuming: Bool) {
        let sessionResumedAt = Date()
        resetGPSBeforeSessionStart()
        if let pausedStartedAt {
            rawPausedSeconds += max(0, sessionResumedAt.timeIntervalSince(pausedStartedAt))
            self.pausedStartedAt = nil
            pausedSeconds = rawPausedSeconds
        }
        if !isResuming {
            driveStartedAt = sessionResumedAt
            driveID = UUID()
            lastProcessedLocationTimestamp = nil
            routeSegmentIndex = 0
            interruptionGaps.removeAll()
            pendingGapStartAt = nil
            lastValidLocation = nil
            rawMovingSeconds = 0
            rawPausedSeconds = 0
            movingSeconds = 0
            pausedSeconds = 0
            routeCoordinates.removeAll(keepingCapacity: true)
        }
        showDriveRecoveryChoice = false
        updateIdleTimerState()
        sessionStartedAt = sessionResumedAt
        startGPSFreshnessMonitoring()
        configureBackgroundLocationUpdates(active: true)
        locationManager.startUpdatingLocation()
        persistActiveDrive(force: true)
        updateDriveLiveActivity(at: sessionResumedAt)
    }

    /// GPS-only session for an acceleration test: no drive draft, journal, live
    /// activity, background updates, or saved record.
    private func beginTestSession() {
        resetGPSBeforeSessionStart()
        updateIdleTimerState()
        startGPSFreshnessMonitoring()
        configureBackgroundLocationUpdates(active: false)
        locationManager.startUpdatingLocation()
    }

    private func completePendingGap(at end: Date) {
        guard let start = pendingGapStartAt else { return }
        pendingGapStartAt = nil
        previousLocation = nil
        guard end > start else { return }
        interruptionGaps.append(DriveInterruptionGap(startAt: start, endAt: end))
        routeSegmentIndex += 1
    }

    private func recordRoutePoint(_ location: CLLocation, force: Bool = false) {
        guard CLLocationCoordinate2DIsValid(location.coordinate),
              location.horizontalAccuracy.isFinite,
              location.horizontalAccuracy >= 0,
              location.horizontalAccuracy <= 35 else { return }

        if let lastPoint = routeCoordinates.last, lastPoint.segmentIndex == routeSegmentIndex {
            let previous = CLLocation(latitude: lastPoint.latitude, longitude: lastPoint.longitude)
            let distance = location.distance(from: previous)
            let timeSinceLastPoint = location.timestamp.timeIntervalSince(lastPoint.timestamp)
            if distance < 2 || (!force && distance < 8 && timeSinceLastPoint < 8) { return }
        }

        let recordedSpeedKmh: Double? = (location.speed.isFinite && location.speed >= 0)
            ? max(0, location.speed * 3.6)
            : nil
        let validAltitude: Double?
        let validVerticalAccuracy: Double?
        if location.verticalAccuracy.isFinite,
           location.verticalAccuracy >= 0,
           location.verticalAccuracy <= 25,
           location.altitude.isFinite {
            validAltitude = location.altitude
            validVerticalAccuracy = location.verticalAccuracy
        } else {
            validAltitude = nil
            validVerticalAccuracy = nil
        }

        let point = DriveRoutePoint(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            timestamp: location.timestamp,
            segmentIndex: routeSegmentIndex,
            speedKmh: recordedSpeedKmh,
            altitudeMeters: validAltitude,
            verticalAccuracy: validVerticalAccuracy
        )
        routeCoordinates.append(point)
        if hasUnfinishedSession, let driveID {
            ActiveDriveStore.shared.appendRoutePoint(
                sessionID: driveID,
                index: routeCoordinates.count - 1,
                point: point,
                forceFlush: force
            ) { [weak self] errorMessage in
                guard let errorMessage else { return }
                self?.drivePersistenceErrorMessage = "Active route couldn't be saved. \(errorMessage)"
            }
        }
    }

    private var supportsBackgroundLocation: Bool {
        (Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])?.contains("location") == true
    }

    private func configureBackgroundLocationUpdates(active: Bool) {
        guard supportsBackgroundLocation else { return }
        locationManager.allowsBackgroundLocationUpdates = active
        locationManager.showsBackgroundLocationIndicator = active
    }

    private func observeAppLifecycle() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification,
            UIApplication.willTerminateNotification
        ]
        for name in names {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    // A test-only session must never keep GPS alive in the background.
                    if name == UIApplication.didEnterBackgroundNotification
                        || name == UIApplication.willTerminateNotification,
                       self.session.isTestSessionActive {
                        self.endAccelerationTest()
                    }
                    self.updateIdleTimerState()
                    if self.hasUnfinishedSession {
                        self.persistActiveDrive(force: true)
                    } else if !self.isGPSStreaming {
                        ActiveDriveStore.shared.flush()
                    }
                }
            }
            lifecycleObservers.append(observer)
        }

        let activeObserver = center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateIdleTimerState()
                self?.refreshGPSFreshness()
                self?.flushUIMetricsToPublishedState()
                self?.persistActiveDrive(force: true)
            }
        }
        lifecycleObservers.append(activeObserver)
    }

    private func persistActiveDrive(force: Bool) {
        guard hasUnfinishedSession, let driveStartedAt, let driveID else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastSnapshotWriteAt) >= 2 else { return }
        lastSnapshotWriteAt = now
        let metadata = ActiveDriveMetadata(
            sessionID: driveID,
            startedAt: driveStartedAt,
            elapsedSeconds: elapsedTime(at: now),
            movingSeconds: rawMovingSeconds,
            pausedSeconds: pausedTime(at: now),
            distanceKm: rawDistanceKm,
            topSpeedKmh: rawTopSpeedKmh,
            routePointCount: routeCoordinates.count,
            updatedAt: now,
            lastLocationAt: lastProcessedLocationTimestamp,
            routeSegmentIndex: routeSegmentIndex,
            interruptionGaps: interruptionGaps,
            pendingGapStartAt: pendingGapStartAt
        )
        ActiveDriveStore.shared.save(metadata) { [weak self] errorMessage in
            guard let errorMessage else { return }
            self?.drivePersistenceErrorMessage = "Active drive couldn't be saved. \(errorMessage)"
        }
    }

    private func restoreActiveDriveSnapshot() {
        ActiveDriveStore.shared.load { [weak self] result in
            guard let self else { return }
            if let errorMessage = result.errorMessage {
                self.drivePersistenceErrorMessage = "Saved drive data couldn't be restored. \(errorMessage)"
            }
            let completedDrives = DriveHistoryStore.shared.drives
            guard let snapshot = result.snapshot else {
                if result.errorMessage == nil {
                    DriveLiveActivityController.shared.reconcile(
                        activeDriveID: nil,
                        state: nil,
                        completedDrives: completedDrives
                    )
                }
                self.isDriveStorageLoading = false
                return
            }

            let alreadyCompleted: Bool
            if let sessionID = snapshot.sessionID {
                alreadyCompleted = completedDrives.contains { $0.id == sessionID }
            } else {
                alreadyCompleted = completedDrives.contains {
                    abs($0.date.timeIntervalSince(snapshot.startedAt)) < 1
                }
            }
            guard !alreadyCompleted else {
                DriveLiveActivityController.shared.reconcile(
                    activeDriveID: nil,
                    state: nil,
                    completedDrives: completedDrives
                )
                ActiveDriveStore.shared.clear { [weak self] errorMessage in
                    guard let errorMessage else { return }
                    self?.drivePersistenceErrorMessage = "Completed drive data couldn't be cleared. \(errorMessage)"
                }
                self.isDriveStorageLoading = false
                return
            }

            self.withSession { $0.restoreDriveForRecovery() }
            self.driveID = snapshot.sessionID ?? UUID()
            self.driveStartedAt = snapshot.startedAt
            self.elapsedSeconds = snapshot.elapsedSeconds
            self.rawMovingSeconds = snapshot.movingSeconds
            self.rawPausedSeconds = snapshot.pausedSeconds
            self.movingSeconds = snapshot.movingSeconds
            self.pausedSeconds = snapshot.pausedSeconds
            self.rawDistanceKm = snapshot.distanceKm
            self.rawTopSpeedKmh = snapshot.topSpeedKmh
            self.distanceKm = snapshot.distanceKm
            self.topSpeedKmh = snapshot.topSpeedKmh
            self.routeCoordinates = snapshot.routeCoordinates
            self.lastProcessedLocationTimestamp = snapshot.lastLocationAt ?? snapshot.routeCoordinates.last?.timestamp
            self.routeSegmentIndex = max(snapshot.routeSegmentIndex, snapshot.routeCoordinates.map(\.segmentIndex).max() ?? 0)
            self.interruptionGaps = snapshot.interruptionGaps
            self.pendingGapStartAt = snapshot.pendingGapStartAt
                ?? self.lastProcessedLocationTimestamp
                ?? snapshot.updatedAt
            self.previousLocation = nil
            self.lastValidLocation = nil
            self.lastSnapshotWriteAt = snapshot.updatedAt
            self.showDriveRecoveryChoice = true
            self.isDriveStorageLoading = false
            DriveLiveActivityController.shared.reconcile(
                activeDriveID: self.driveID,
                state: self.liveActivityState(),
                completedDrives: completedDrives
            )
        }
    }

    func dismissDrivePersistenceError() {
        drivePersistenceErrorMessage = nil
    }

    private static let accelerationBestKeyPrefix = "speedometer.acceleration.best."

    private func restoreAccelerationSettings() {
        if let data = defaults.data(forKey: accelerationAttemptsStorageKey),
           let storedAttempts = try? JSONDecoder().decode([AccelerationAttempt].self, from: data) {
            accelerationAttempts = storedAttempts.sorted { $0.date > $1.date }
        }

        let presetKey = "speedometer.acceleration.preset"
        let customTargetKey = "speedometer.acceleration.customTarget"
        let savedPreset = defaults.object(forKey: presetKey) as? Int ?? 100
        accelerationPreset = (Self.accelerationPresetValuesKmh + [-1]).contains(savedPreset) ? savedPreset : 50
        customAccelerationTargetKmh = min(max(defaults.object(forKey: customTargetKey) as? Int ?? 80, 20), 240)
        accelerationTargetKmh = accelerationPreset == -1
            ? Double(customAccelerationTargetKmh)
            : Self.accelerationTargetKmh(forPreset: accelerationPreset)
        loadBestAccelerationTime()
    }

    private func loadBestAccelerationTime() {
        let targetKmh = Int(accelerationTargetKmh.rounded())
        let recordedBest = accelerationAttempts
            .filter { $0.targetKmh == targetKmh }
            .map(\.duration)
            .min()
        let key = Self.accelerationBestKeyPrefix + "\(targetKmh)"
        bestAccelerationTime = recordedBest ?? defaults.object(forKey: key) as? Double
    }

    private func persistAccelerationAttempts() {
        guard let data = try? JSONEncoder().encode(accelerationAttempts) else { return }
        defaults.set(data, forKey: accelerationAttemptsStorageKey)
    }

    func simulateSessionStartForTesting(at date: Date = .now) {
        driveID = UUID()
        driveStartedAt = date
        withSession { _ = $0.begin(.drive) }
        sessionStartedAt = date
        pausedStartedAt = nil
        rawMovingSeconds = 0
        rawPausedSeconds = 0
        rawDistanceKm = 0
        rawTopSpeedKmh = 0
    }

    func simulateLocationSampleForTesting(_ location: CLLocation, receivedAt: Date) {
        locationManager(locationManager, didUpdateLocations: [location])
        flushUIMetricsToPublishedState()
        _ = receivedAt
    }

    func simulatePauseForTesting(at date: Date) {
        guard isSessionActive else { return }
        if let sessionStartedAt {
            elapsedSeconds += max(0, date.timeIntervalSince(sessionStartedAt))
        }
        sessionStartedAt = nil
        pausedStartedAt = date
        pendingGapStartAt = pendingGapStartAt ?? lastProcessedLocationTimestamp ?? date
        withSession { $0.pauseDrive() }
        hasGPSFix = false
        lastValidGPSFixAt = nil
        previousLocation = nil
        lastValidLocationMonotonicAt = nil
        resetDisplayedSpeedImmediate()
    }

    func simulateResumeForTesting(at date: Date) {
        guard !isSessionActive, hasUnfinishedSession else { return }
        if let pausedStartedAt {
            rawPausedSeconds += max(0, date.timeIntervalSince(pausedStartedAt))
            self.pausedStartedAt = nil
            pausedSeconds = rawPausedSeconds
        }
        withSession { _ = $0.begin(.drive) }
        sessionStartedAt = date
        previousLocation = nil
    }

    private func updateAccelerationTest(
        speedKmh: Double,
        speedAccuracy: Double,
        atMonotonic timestamp: TimeInterval
    ) {
        guard hasCurrentGPSFix else { return }
        let outcome = withAcceleration {
            $0.process(
                AccelerationSample(
                    timestamp: timestamp,
                    speedKmh: speedKmh,
                    speedAccuracyMetersPerSecond: speedAccuracy
                )
            )
        }
        switch outcome {
        case .none, .started:
            break
        case .completed(_, _, let duration):
            completeAccelerationTest(duration: duration, at: Date())
        case .interrupted:
            accelerationResult = nil
            isNewAccelerationBest = false
            accelerationInterruptedForGPS = true
        }
    }

    private func completeAccelerationTest(duration: TimeInterval, at date: Date) {
        let targetKmh = Int(accelerationTargetKmh.rounded())
        let previousBest = bestAccelerationTime
        accelerationResult = duration
        accelerationAttempts.insert(AccelerationAttempt(targetKmh: targetKmh, duration: duration, date: date), at: 0)
        persistAccelerationAttempts()

        if previousBest.map({ duration < $0 }) ?? true {
            bestAccelerationTime = duration
            isNewAccelerationBest = true
        }
        if let bestAccelerationTime {
            defaults.set(bestAccelerationTime, forKey: Self.accelerationBestKeyPrefix + "\(targetKmh)")
        }
    }
}

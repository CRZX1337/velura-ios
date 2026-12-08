import CoreLocation
import Foundation
import UIKit

enum AccelerationTestState: Equatable {
    case ready
    case waitingForMovement
    case timing
    case completed
}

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
    @Published private(set) var isSessionActive = false
    @Published private(set) var isOverspeedWarningActive = false
    @Published private(set) var hasUnfinishedSession = false
    @Published private(set) var isDriveStorageLoading = true
    @Published private(set) var isFinishingSession = false
    @Published var drivePersistenceErrorMessage: String?
    @Published var showDriveRecoveryChoice = false
    @Published private(set) var accelerationPreset = 50
    /// A test run must never become a drive record.
    private(set) var isAccelerationTest = false
    @Published private(set) var customAccelerationTargetKmh = 80
    @Published private(set) var accelerationTargetKmh = 50.0
    @Published private(set) var accelerationState: AccelerationTestState = .ready
    @Published private(set) var accelerationResult: TimeInterval?
    @Published private(set) var bestAccelerationTime: TimeInterval?
    @Published private(set) var accelerationAttempts: [AccelerationAttempt] = []
    @Published private(set) var isNewAccelerationBest = false
    @Published var showLocationAlert = false

    private let locationManager = CLLocationManager()
    private let defaults = UserDefaults.standard
    private let accelerationAttemptsStorageKey = "speedometer.acceleration.attempts"
    private let gpsFixStaleAfter = GPSLocationFilter.freshnessWindow
    private var gpsFreshnessTimer: Timer?
    private var previousLocation: CLLocation?
    private var lastValidLocation: CLLocation?
    @Published private(set) var routeCoordinates: [DriveRoutePoint] = []
    private var sessionStartedAt: Date?
    private var pausedStartedAt: Date?
    private var driveStartedAt: Date?
    private var driveID: UUID?
    private var lastProcessedLocationTimestamp: Date?
    private var routeSegmentIndex = 0
    private var interruptionGaps: [DriveInterruptionGap] = []
    private var pendingGapStartAt: Date?
    private var isAwaitingDriveRecoveryDecision = false
    private var accelerationRunStartedAt: Date?
    @Published private(set) var canBeginAccelerationRun = false
    private var pendingAccelerationArm = false
    private var pendingSessionStart = false
    private let accelerationStartThresholdKmh = 2.0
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

    override init() {
        authorizationStatus = locationManager.authorizationStatus
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = 5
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
        guard isSessionActive, let lastValidGPSFixAt, !locationUpdateFailed else { return false }
        return !GPSLocationFilter.isFresh(lastAcceptedAt: lastValidGPSFixAt, now: .now)
    }

    private var hasCurrentGPSFix: Bool {
        guard isSessionActive,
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
            return isSessionActive ? "SEARCHING FOR GPS" : "GPS READY"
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
            return isSessionActive ? "Searching for a fresh GPS fix" : "Ready when you are"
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
            if isSessionActive && !hasCurrentGPSFix { return gpsStatusTitle }
            if authorizationStatus == .denied || authorizationStatus == .restricted { return gpsStatusTitle }
            return "READY"
        case .waitingForMovement:
            if !isSessionActive || !hasCurrentGPSFix { return gpsStatusTitle }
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
            if (isSessionActive && !hasCurrentGPSFix) || authorizationStatus == .denied || authorizationStatus == .restricted {
                return gpsStatusDetail
            }
            return "Start from a standstill to begin timing"
        case .waitingForMovement:
            if !isSessionActive || !hasCurrentGPSFix {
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
        let shouldKeepAwake = isSessionActive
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
        guard !isAwaitingDriveRecoveryDecision else {
            showDriveRecoveryChoice = true
            return
        }

        switch locationManager.authorizationStatus {
        case .notDetermined:
            pendingSessionStart = true
            locationManager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            pendingAccelerationArm = false
            isAccelerationTest = false
            accelerationState = .ready
            showLocationAlert = true
        case .authorizedAlways, .authorizedWhenInUse:
            beginSession()
        @unknown default:
            pendingAccelerationArm = false
            isAccelerationTest = false
            accelerationState = .ready
            showLocationAlert = true
        }
    }

    func resumeRecoveredDrive() {
        guard hasUnfinishedSession else {
            showDriveRecoveryChoice = false
            return
        }
        isAwaitingDriveRecoveryDecision = false
        showDriveRecoveryChoice = false
        startSession()
    }

    static let accelerationPresetValuesKmh: [Int] = [20, 50, 100, 200, 97, 161]

    func selectAccelerationPreset(_ preset: Int) {
        guard Self.accelerationPresetValuesKmh.contains(preset) else { return }
        accelerationPreset = preset
        accelerationTargetKmh = Double(preset)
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
        guard !isAwaitingDriveRecoveryDecision else {
            showDriveRecoveryChoice = true
            return
        }
        guard accelerationState != .waitingForMovement && accelerationState != .timing else { return }
        accelerationResult = nil
        isNewAccelerationBest = false
        accelerationInterruptedForGPS = false
        accelerationRunStartedAt = nil
        accelerationState = .waitingForMovement
        canBeginAccelerationRun = hasCurrentGPSFix && rawSpeedKmh < accelerationStartThresholdKmh

        isAccelerationTest = true
        guard isSessionActive else {
            pendingAccelerationArm = true
            startSession()
            return
        }
    }

    func resetAccelerationTest() {
        isAccelerationTest = false
        pendingAccelerationArm = false
        canBeginAccelerationRun = false
        accelerationRunStartedAt = nil
        accelerationResult = nil
        isNewAccelerationBest = false
        accelerationInterruptedForGPS = false
        accelerationState = .ready
    }

    func accelerationElapsed(at date: Date = .now) -> TimeInterval {
        if accelerationState == .timing, let accelerationRunStartedAt {
            return max(0, date.timeIntervalSince(accelerationRunStartedAt))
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

        let targetKey = "speedometer.acceleration.best.\(attempt.targetKmh)"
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
        guard isSessionActive else { return }
        let pausedAt = Date()
        if let sessionStartedAt {
            elapsedSeconds += max(0, pausedAt.timeIntervalSince(sessionStartedAt))
        }
        sessionStartedAt = nil
        pausedStartedAt = pausedAt
        pendingGapStartAt = pendingGapStartAt ?? lastProcessedLocationTimestamp ?? pausedAt
        isSessionActive = false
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
            resetAccelerationTest()
        }
        accelerationInterruptedForGPS = false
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
            isSessionActive = false
            updateIdleTimerState()
            stopGPSFreshnessMonitoring()
            hasGPSFix = false
            lastValidGPSFixAt = nil
            resetDisplayedSpeedImmediate()
            flushUIMetricsToPublishedState()
            previousLocation = nil
            configureBackgroundLocationUpdates(active: false)
            locationManager.stopUpdatingLocation()
            updateOverspeedWarning(triggerHaptic: false)
        }

        if let lastValidLocation {
            recordRoutePoint(lastValidLocation, force: true)
        }
        completePendingGap(at: finishedAt)
        let duration = elapsedTime(at: finishedAt)
        guard duration > 0 else {
            endDriveLiveActivity(at: finishedAt)
            resetSession()
            return
        }

        if isAccelerationTest {
            isAccelerationTest = false
            isFinishingSession = false
            endDriveLiveActivity(at: finishedAt)
            resetSession()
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
        isFinishingSession = true
        updateDriveLiveActivity(at: finishedAt, allowRequest: false)
        persistActiveDrive(force: true)
        DriveHistoryStore.shared.add(drive) { [weak self] errorMessage in
            guard let self, self.hasUnfinishedSession else { return }
            self.isFinishingSession = false
            guard let errorMessage else {
                self.endDriveLiveActivity(at: finishedAt)
                self.resetSession()
                return
            }
            self.drivePersistenceErrorMessage = "Completed drive couldn't be saved. \(errorMessage)"
        }
    }

    func resetSession() {
        guard !isFinishingSession else { return }
        if hasUnfinishedSession {
            endDriveLiveActivity(at: .now)
        }
        if isSessionActive {
            configureBackgroundLocationUpdates(active: false)
            locationManager.stopUpdatingLocation()
        }
        pendingSessionStart = false
        isSessionActive = false
        updateIdleTimerState()
        stopGPSFreshnessMonitoring()
        hasUnfinishedSession = false
        isAwaitingDriveRecoveryDecision = false
        showDriveRecoveryChoice = false
        driveID = nil
        lastProcessedLocationTimestamp = nil
        routeSegmentIndex = 0
        interruptionGaps.removeAll()
        pendingGapStartAt = nil
        ActiveDriveStore.shared.clear { [weak self] errorMessage in
            guard let errorMessage else { return }
            self?.drivePersistenceErrorMessage = "Active drive data couldn't be cleared. \(errorMessage)"
        }
        isFinishingSession = false
        lastSnapshotWriteAt = .distantPast
        if accelerationState == .waitingForMovement || accelerationState == .timing {
            resetAccelerationTest()
        }
        accelerationInterruptedForGPS = false
        sessionStartedAt = nil
        pausedStartedAt = nil
        driveStartedAt = nil
        previousLocation = nil
        lastValidLocation = nil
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

            if isSessionActive {
                let interruptionAt = Date()
                if let sessionStartedAt {
                    elapsedSeconds += max(0, interruptionAt.timeIntervalSince(sessionStartedAt))
                }
                sessionStartedAt = nil
                isSessionActive = false
                updateIdleTimerState()
                stopGPSFreshnessMonitoring()
                pendingGapStartAt = pendingGapStartAt ?? lastProcessedLocationTimestamp ?? interruptionAt
                configureBackgroundLocationUpdates(active: false)
                locationManager.stopUpdatingLocation()
                isAwaitingDriveRecoveryDecision = hasUnfinishedSession
                persistActiveDrive(force: true)
                updateDriveLiveActivity(at: interruptionAt)
                if hasUnfinishedSession {
                    showLocationAlert = true
                }
            }
            updateOverspeedWarning(triggerHaptic: false)
        }
        if pendingSessionStart {
            switch authorizationStatus {
            case .authorizedAlways, .authorizedWhenInUse:
                pendingSessionStart = false
                beginSession()
            case .denied, .restricted:
                pendingSessionStart = false
                pendingAccelerationArm = false
                accelerationState = .ready
                showLocationAlert = true
            default:
                break
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard isSessionActive else { return }
        let receivedAt = Date()
        var receivedValidLocation = false
        var wasFirstFix = !hasGPSFix
        let filter = GPSLocationFilter()

        for location in locations.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard lastProcessedLocationTimestamp.map({ location.timestamp > $0 }) ?? true else { continue }

            if let issue = filter.issue(for: location, receivedAt: receivedAt, previousLocation: previousLocation) {
                rejectGPSLocationSample(issue, at: receivedAt)
                continue
            }

            if pendingGapStartAt == nil,
               let previousLocation,
               location.timestamp.timeIntervalSince(previousLocation.timestamp) > gpsFixStaleAfter {
                pendingGapStartAt = lastProcessedLocationTimestamp ?? previousLocation.timestamp
            }
            if pendingGapStartAt != nil {
                completePendingGap(at: location.timestamp)
            }
            lastProcessedLocationTimestamp = location.timestamp
            receivedValidLocation = true

            rawHorizontalAccuracy = location.horizontalAccuracy
            if !hasGPSFix { hasGPSFix = true }
            lastValidGPSFixAt = receivedAt
            if locationUpdateFailed { locationUpdateFailed = false }
            if gpsDataQualityIssue != nil { gpsDataQualityIssue = nil }
            lastValidLocation = location
            recordRoutePoint(location)

            let measuredSpeed: Double
            if location.speed >= 0 {
                let kmh = location.speed * 3.6
                measuredSpeed = kmh < 1.0 ? 0 : kmh
            } else {
                measuredSpeed = 0
            }
            rawSpeedKmh = measuredSpeed
            _ = speedSmoother.update(rawSpeedKmh: measuredSpeed)
            rawTopSpeedKmh = max(rawTopSpeedKmh, measuredSpeed)
            updateAccelerationTest(speedKmh: measuredSpeed, at: location.timestamp)
            updateOverspeedWarning(triggerHaptic: true)

            if let previousLocation {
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
            persistActiveDrive(force: false)
            updateDriveLiveActivity(at: receivedAt)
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
        let shouldWarn = isSessionActive && hasCurrentGPSFix && overspeedWarningEnabled && rawSpeedKmh >= overspeedThresholdKmh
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
        guard isSessionActive, let lastValidGPSFixAt else { return }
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
        guard isSessionActive,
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
        guard isSessionActive, hasGPSFix else { return }
        stopGPSFreshnessMonitoring()
        hasGPSFix = false
        resetDisplayedSpeedImmediate()
        gpsDataQualityIssue = nil
        pendingGapStartAt = pendingGapStartAt
            ?? lastProcessedLocationTimestamp
            ?? lastValidGPSFixAt
            ?? date
        previousLocation = nil
        interruptAccelerationTestForGPSIssue()
        persistActiveDrive(force: true)
        updateDriveLiveActivity(at: date)
        updateOverspeedWarning(triggerHaptic: false)
    }

    private func interruptAccelerationTestForGPSIssue() {
        guard accelerationState == .waitingForMovement || accelerationState == .timing else { return }
        pendingAccelerationArm = false
        canBeginAccelerationRun = false
        accelerationRunStartedAt = nil
        accelerationResult = nil
        isNewAccelerationBest = false
        accelerationState = .ready
        accelerationInterruptedForGPS = true
    }

    private func beginSession() {
        guard !isSessionActive else { return }
        let sessionResumedAt = Date()
        hasGPSFix = false
        lastValidGPSFixAt = nil
        locationUpdateFailed = false
        gpsDataQualityIssue = nil
        rawHorizontalAccuracy = -1
        horizontalAccuracy = -1
        resetDisplayedSpeedImmediate()
        if pendingAccelerationArm {
            pendingAccelerationArm = false
            accelerationState = .waitingForMovement
            canBeginAccelerationRun = false
        }
        if let pausedStartedAt {
            rawPausedSeconds += max(0, sessionResumedAt.timeIntervalSince(pausedStartedAt))
            self.pausedStartedAt = nil
            pausedSeconds = rawPausedSeconds
        }
        if !hasUnfinishedSession {
            hasUnfinishedSession = true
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
        isAwaitingDriveRecoveryDecision = false
        isSessionActive = true
        updateIdleTimerState()
        sessionStartedAt = sessionResumedAt
        previousLocation = nil
        startGPSFreshnessMonitoring()
        configureBackgroundLocationUpdates(active: true)
        locationManager.startUpdatingLocation()
        persistActiveDrive(force: true)
        updateDriveLiveActivity(at: sessionResumedAt)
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
                    self?.updateIdleTimerState()
                    if self?.hasUnfinishedSession == true {
                        self?.persistActiveDrive(force: true)
                    } else {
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

            self.hasUnfinishedSession = true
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
            self.isAwaitingDriveRecoveryDecision = true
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
            : Double(accelerationPreset)
        loadBestAccelerationTime()
    }

    private func loadBestAccelerationTime() {
        let targetKmh = Int(accelerationTargetKmh.rounded())
        let recordedBest = accelerationAttempts
            .filter { $0.targetKmh == targetKmh }
            .map(\.duration)
            .min()
        let key = "speedometer.acceleration.best.\(targetKmh)"
        bestAccelerationTime = recordedBest ?? defaults.object(forKey: key) as? Double
    }

    private func persistAccelerationAttempts() {
        guard let data = try? JSONEncoder().encode(accelerationAttempts) else { return }
        defaults.set(data, forKey: accelerationAttemptsStorageKey)
    }

    func simulateSessionStartForTesting(at date: Date = .now) {
        driveID = UUID()
        driveStartedAt = date
        hasUnfinishedSession = true
        isSessionActive = true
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
        isSessionActive = false
        hasGPSFix = false
        lastValidGPSFixAt = nil
        previousLocation = nil
        resetDisplayedSpeedImmediate()
    }

    func simulateResumeForTesting(at date: Date) {
        guard !isSessionActive, hasUnfinishedSession else { return }
        if let pausedStartedAt {
            rawPausedSeconds += max(0, date.timeIntervalSince(pausedStartedAt))
            self.pausedStartedAt = nil
            pausedSeconds = rawPausedSeconds
        }
        isSessionActive = true
        sessionStartedAt = date
        previousLocation = nil
    }

    private func updateAccelerationTest(speedKmh: Double, at timestamp: Date) {
        guard hasCurrentGPSFix else { return }
        switch accelerationState {
        case .waitingForMovement:
            if speedKmh < accelerationStartThresholdKmh {
                canBeginAccelerationRun = true
            } else if canBeginAccelerationRun {
                canBeginAccelerationRun = false
                accelerationRunStartedAt = timestamp
                accelerationState = .timing
            }
        case .timing:
            guard speedKmh >= accelerationTargetKmh else { return }
            let result = max(0, timestamp.timeIntervalSince(accelerationRunStartedAt ?? timestamp))
            let targetKmh = Int(accelerationTargetKmh.rounded())
            let previousBest = bestAccelerationTime
            accelerationResult = result
            accelerationState = .completed
            accelerationAttempts.insert(AccelerationAttempt(targetKmh: targetKmh, duration: result, date: timestamp), at: 0)
            persistAccelerationAttempts()

            if previousBest == nil || result < previousBest! {
                bestAccelerationTime = result
                isNewAccelerationBest = true
            }
            if let bestAccelerationTime {
                defaults.set(bestAccelerationTime, forKey: "speedometer.acceleration.best.\(targetKmh)")
            }
        case .ready, .completed:
            break
        }
    }
}

import Foundation

/// One accepted GPS sample handed to the drive recorder. Plain values keep the
/// recorder portable and testable without CoreLocation.
struct DriveRecordingSample: Equatable {
    let latitude: Double
    let longitude: Double
    let timestamp: Date
    let horizontalAccuracy: Double
    /// Reported GPS speed in km/h, or nil when the fix had no valid speed.
    let speedKmh: Double?
    let altitudeMeters: Double?
    let verticalAccuracy: Double?

    init(
        latitude: Double,
        longitude: Double,
        timestamp: Date,
        horizontalAccuracy: Double,
        speedKmh: Double? = nil,
        altitudeMeters: Double? = nil,
        verticalAccuracy: Double? = nil
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.timestamp = timestamp
        self.horizontalAccuracy = horizontalAccuracy
        self.speedKmh = speedKmh
        self.altitudeMeters = altitudeMeters
        self.verticalAccuracy = verticalAccuracy
    }
}

struct DriveRecordingOutcome: Equatable {
    let appendedRoutePoint: DriveRoutePoint?
    let completedGap: Bool
}

/// Owns the accumulated state of a drive recording: distance, top speed,
/// moving time, route points, interruption gaps and segment changes.
///
/// It has no GPS, timer or persistence dependency; `SpeedometerModel` feeds it
/// accepted samples and mirrors its values into published state.
struct DriveSessionRecorder: Equatable {
    struct Configuration: Equatable {
        var maximumSampleGap: TimeInterval = 5
        var movingSpeedThresholdKmh: Double = 3
        var maximumRouteHorizontalAccuracy: Double = 35
        var maximumRouteAltitudeAccuracy: Double = 25
        var minimumRoutePointDistanceMeters: Double = 2
        var routeSamplingDistanceMeters: Double = 8
        var routeSamplingInterval: TimeInterval = 8
    }

    let configuration: Configuration

    private(set) var routeCoordinates: [DriveRoutePoint] = []
    private(set) var routeSegmentIndex = 0
    private(set) var interruptionGaps: [DriveInterruptionGap] = []
    private(set) var pendingGapStartAt: Date?
    private(set) var lastProcessedLocationTimestamp: Date?
    private(set) var distanceKm = 0.0
    private(set) var topSpeedKmh = 0.0
    private(set) var movingSeconds = 0.0

    private var previousSample: DriveRecordingSample?

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    mutating func reset() {
        routeCoordinates.removeAll()
        routeSegmentIndex = 0
        interruptionGaps.removeAll()
        pendingGapStartAt = nil
        lastProcessedLocationTimestamp = nil
        distanceKm = 0
        topSpeedKmh = 0
        movingSeconds = 0
        previousSample = nil
    }

    /// Restores a recovered draft so new samples continue its route and metrics.
    mutating func restore(from snapshot: ActiveDriveSnapshot) {
        routeCoordinates = snapshot.routeCoordinates
        routeSegmentIndex = max(
            snapshot.routeSegmentIndex,
            snapshot.routeCoordinates.map(\.segmentIndex).max() ?? 0
        )
        interruptionGaps = snapshot.interruptionGaps
        lastProcessedLocationTimestamp = snapshot.lastLocationAt ?? snapshot.routeCoordinates.last?.timestamp
        pendingGapStartAt = snapshot.pendingGapStartAt
            ?? lastProcessedLocationTimestamp
            ?? snapshot.updatedAt
        distanceKm = snapshot.distanceKm
        topSpeedKmh = snapshot.topSpeedKmh
        movingSeconds = snapshot.movingSeconds
        previousSample = nil
    }

    /// Marks the start of a known gap (pause, permission loss, GPS failure).
    mutating func beginGap(at fallbackDate: Date) {
        guard pendingGapStartAt == nil else { return }
        pendingGapStartAt = lastProcessedLocationTimestamp ?? fallbackDate
        previousSample = nil
    }

    @discardableResult
    mutating func completePendingGap(at end: Date) -> Bool {
        guard let start = pendingGapStartAt else { return false }
        pendingGapStartAt = nil
        previousSample = nil
        guard end > start else { return false }
        interruptionGaps.append(DriveInterruptionGap(startAt: start, endAt: end))
        routeSegmentIndex += 1
        return true
    }

    /// Records one accepted driving sample. A gap longer than
    /// `maximumSampleGap` is completed before metrics are accumulated so the
    /// jump never becomes distance or moving time.
    @discardableResult
    mutating func record(_ sample: DriveRecordingSample) -> DriveRecordingOutcome {
        var completedGap = false

        if pendingGapStartAt == nil,
           let lastTimestamp = lastProcessedLocationTimestamp,
           sample.timestamp.timeIntervalSince(lastTimestamp) > configuration.maximumSampleGap {
            pendingGapStartAt = lastTimestamp
        }
        if pendingGapStartAt != nil {
            completedGap = completePendingGap(at: sample.timestamp)
        }

        lastProcessedLocationTimestamp = sample.timestamp

        let measuredSpeedKmh: Double = {
            guard let speed = sample.speedKmh, speed.isFinite, speed >= 0 else { return 0 }
            return speed < 1 ? 0 : speed
        }()
        topSpeedKmh = max(topSpeedKmh, measuredSpeedKmh)

        if let previousSample {
            let timeDelta = sample.timestamp.timeIntervalSince(previousSample.timestamp)
            if timeDelta > 0, timeDelta <= configuration.maximumSampleGap {
                let distanceMeters = Self.distanceMeters(
                    fromLatitude: previousSample.latitude,
                    longitude: previousSample.longitude,
                    toLatitude: sample.latitude,
                    longitude: sample.longitude
                )
                distanceKm += distanceMeters / 1_000
                let segmentImpliedSpeedKmh = (distanceMeters / timeDelta) * 3.6
                if measuredSpeedKmh >= configuration.movingSpeedThresholdKmh
                    || segmentImpliedSpeedKmh >= configuration.movingSpeedThresholdKmh {
                    movingSeconds += timeDelta
                }
            }
        }
        self.previousSample = sample

        let point = appendRoutePoint(sample, force: false)
        return DriveRecordingOutcome(appendedRoutePoint: point, completedGap: completedGap)
    }

    /// Appends a final point without re-counting distance or moving time.
    @discardableResult
    mutating func appendRoutePoint(_ sample: DriveRecordingSample, force: Bool) -> DriveRoutePoint? {
        guard sample.latitude.isFinite,
              sample.longitude.isFinite,
              sample.latitude >= -90,
              sample.latitude <= 90,
              sample.longitude >= -180,
              sample.longitude <= 180,
              sample.horizontalAccuracy.isFinite,
              sample.horizontalAccuracy >= 0,
              sample.horizontalAccuracy <= configuration.maximumRouteHorizontalAccuracy else {
            return nil
        }

        if let lastPoint = routeCoordinates.last, lastPoint.segmentIndex == routeSegmentIndex {
            let distance = Self.distanceMeters(
                fromLatitude: lastPoint.latitude,
                longitude: lastPoint.longitude,
                toLatitude: sample.latitude,
                longitude: sample.longitude
            )
            let timeSinceLastPoint = sample.timestamp.timeIntervalSince(lastPoint.timestamp)
            if distance < configuration.minimumRoutePointDistanceMeters {
                return nil
            }
            if !force,
               distance < configuration.routeSamplingDistanceMeters,
               timeSinceLastPoint < configuration.routeSamplingInterval {
                return nil
            }
        }

        let recordedSpeedKmh: Double?
        if let speed = sample.speedKmh, speed.isFinite, speed >= 0 {
            recordedSpeedKmh = max(0, speed)
        } else {
            recordedSpeedKmh = nil
        }

        let validAltitude: Double?
        let validVerticalAccuracy: Double?
        if let altitude = sample.altitudeMeters,
           altitude.isFinite,
           let verticalAccuracy = sample.verticalAccuracy,
           verticalAccuracy.isFinite,
           verticalAccuracy >= 0,
           verticalAccuracy <= configuration.maximumRouteAltitudeAccuracy {
            validAltitude = altitude
            validVerticalAccuracy = verticalAccuracy
        } else {
            validAltitude = nil
            validVerticalAccuracy = nil
        }

        let point = DriveRoutePoint(
            latitude: sample.latitude,
            longitude: sample.longitude,
            timestamp: sample.timestamp,
            segmentIndex: routeSegmentIndex,
            speedKmh: recordedSpeedKmh,
            altitudeMeters: validAltitude,
            verticalAccuracy: validVerticalAccuracy
        )
        routeCoordinates.append(point)
        return point
    }

    func makeActiveDriveMetadata(
        sessionID: UUID,
        startedAt: Date,
        elapsedSeconds: TimeInterval,
        pausedSeconds: TimeInterval,
        updatedAt: Date
    ) -> ActiveDriveMetadata {
        ActiveDriveMetadata(
            sessionID: sessionID,
            startedAt: startedAt,
            elapsedSeconds: elapsedSeconds,
            movingSeconds: movingSeconds,
            pausedSeconds: pausedSeconds,
            distanceKm: distanceKm,
            topSpeedKmh: topSpeedKmh,
            routePointCount: routeCoordinates.count,
            updatedAt: updatedAt,
            lastLocationAt: lastProcessedLocationTimestamp,
            routeSegmentIndex: routeSegmentIndex,
            interruptionGaps: interruptionGaps,
            pendingGapStartAt: pendingGapStartAt
        )
    }

    func makeDriveRecord(
        id: UUID,
        date: Date,
        duration: TimeInterval,
        pausedDuration: TimeInterval?
    ) -> DriveRecord {
        let recordedMoving = min(movingSeconds, max(0, duration))
        return DriveRecord(
            id: id,
            date: date,
            duration: duration,
            movingDuration: recordedMoving > 0 ? recordedMoving : nil,
            pausedDuration: pausedDuration,
            distanceKm: distanceKm,
            topSpeedKmh: topSpeedKmh,
            routeCoordinates: routeCoordinates.count >= 2 ? routeCoordinates : [],
            interruptionGaps: interruptionGaps
        )
    }

    /// Spherical distance in meters, matching the insights elevation math.
    static func distanceMeters(
        fromLatitude lat1: Double,
        longitude lon1: Double,
        toLatitude lat2: Double,
        longitude lon2: Double
    ) -> Double {
        let earthRadiusMeters = 6_371_000.0
        let dLat = (lat2 - lat1) * .pi / 180
        let dLon = (lon2 - lon1) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(lat1 * .pi / 180) * cos(lat2 * .pi / 180) * sin(dLon / 2) * sin(dLon / 2)
        let c = 2 * atan2(sqrt(a), sqrt(max(0, 1 - a)))
        let distance = earthRadiusMeters * c
        return distance.isFinite ? distance : 0
    }
}

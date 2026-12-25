import Foundation

/// Shared duration/speed math for drive records, insights and live session state.
///
/// Two averages are intentionally distinct:
/// - **Total average** divides distance by elapsed duration, so pauses lower it.
/// - **Moving average** divides distance by moving duration, excluding pauses.
///   Drives recorded before moving duration existed have no moving average; they
///   are never mixed into a moving denominator without a matching distance.
enum DriveMetrics {
    static func totalAverageSpeedKmh(distanceKm: Double, duration: TimeInterval) -> Double {
        guard distanceKm.isFinite, duration.isFinite, distanceKm > 0, duration > 0 else { return 0 }
        return distanceKm / (duration / 3_600)
    }

    static func movingAverageSpeedKmh(distanceKm: Double, movingDuration: TimeInterval?) -> Double? {
        guard let movingDuration,
              movingDuration.isFinite,
              movingDuration > 0,
              distanceKm.isFinite,
              distanceKm > 0 else { return nil }
        return distanceKm / (movingDuration / 3_600)
    }

    /// Aggregates drives without losing the provenance of moving durations.
    struct Aggregate: Equatable {
        let driveCount: Int
        let totalDistanceKm: Double
        let totalDuration: TimeInterval
        let recordedMovingDuration: TimeInterval
        let recordedMovingDistanceKm: Double
        let drivesWithMovingDuration: Int
    }

    static func aggregate(drives: [DriveRecord]) -> Aggregate {
        var totalDistance = 0.0
        var totalDuration = 0.0
        var recordedMovingDuration = 0.0
        var recordedMovingDistance = 0.0
        var drivesWithMovingDuration = 0

        for drive in drives {
            let distance = drive.distanceKm.isFinite ? max(0, drive.distanceKm) : 0
            let duration = drive.duration.isFinite ? max(0, drive.duration) : 0
            totalDistance += distance
            totalDuration += duration
            if let moving = drive.movingDuration, moving.isFinite, moving > 0 {
                recordedMovingDuration += moving
                recordedMovingDistance += distance
                drivesWithMovingDuration += 1
            }
        }

        return Aggregate(
            driveCount: drives.count,
            totalDistanceKm: totalDistance,
            totalDuration: totalDuration,
            recordedMovingDuration: recordedMovingDuration,
            recordedMovingDistanceKm: recordedMovingDistance,
            drivesWithMovingDuration: drivesWithMovingDuration
        )
    }

    static func totalAverageSpeedKmh(for aggregate: Aggregate) -> Double {
        totalAverageSpeedKmh(distanceKm: aggregate.totalDistanceKm, duration: aggregate.totalDuration)
    }

    static func movingAverageSpeedKmh(for aggregate: Aggregate) -> Double? {
        guard aggregate.drivesWithMovingDuration > 0 else { return nil }
        return movingAverageSpeedKmh(
            distanceKm: aggregate.recordedMovingDistanceKm,
            movingDuration: aggregate.recordedMovingDuration
        )
    }
}

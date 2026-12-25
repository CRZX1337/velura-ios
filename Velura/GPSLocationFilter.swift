import CoreLocation
import Foundation

enum GPSLocationIssue: Equatable {
    case stale
    case inaccurate
    case implausible

    var title: String {
        switch self {
        case .stale: "GPS STALE"
        case .inaccurate, .implausible: "GPS UNRELIABLE"
        }
    }

    var detail: String {
        switch self {
        case .stale: "Ignoring an outdated location sample"
        case .inaccurate: "Poor GPS accuracy · waiting for a better fix"
        case .implausible: "Ignoring an implausible GPS sample"
        }
    }
}

struct GPSLocationFilter {
    static let freshnessWindow: TimeInterval = 5

    private let maximumSampleAge = GPSLocationFilter.freshnessWindow
    private let maximumHorizontalAccuracy: CLLocationAccuracy = 35
    /// Reject samples whose reported speed error is so large that the speed
    /// reading (and any drive/acceleration math built on it) is meaningless.
    /// Acceleration timing applies a stricter 2 m/s gate on top of this.
    static let maximumSpeedAccuracy: Double = 5
    private let maximumPlausibleSpeedKmh = 360.0
    private let maximumPlausibleSpeedMetersPerSecond = 100.0
    private let maximumPositionErrorAllowance: CLLocationDistance = 40
    private let minimumPositionErrorAllowance: CLLocationDistance = 10

    static func isFresh(lastAcceptedAt: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(lastAcceptedAt)
        return age.isFinite && age >= 0 && age <= freshnessWindow
    }

    func issue(
        for location: CLLocation,
        receivedAt: Date,
        previousLocation: CLLocation?
    ) -> GPSLocationIssue? {
        let age = receivedAt.timeIntervalSince(location.timestamp)
        guard age.isFinite, age >= -1, age <= maximumSampleAge else { return .stale }

        guard CLLocationCoordinate2DIsValid(location.coordinate),
              location.horizontalAccuracy.isFinite,
              location.horizontalAccuracy >= 0,
              location.horizontalAccuracy <= maximumHorizontalAccuracy else {
            return .inaccurate
        }

        guard location.speed.isFinite else { return .inaccurate }
        let hasValidSpeed = location.speed >= 0
        if hasValidSpeed {
            guard location.speed * 3.6 <= maximumPlausibleSpeedKmh else { return .implausible }
        }
        guard location.speedAccuracy.isFinite else { return .inaccurate }
        if hasValidSpeed && location.speedAccuracy >= 0 && location.speedAccuracy > Self.maximumSpeedAccuracy {
            return .inaccurate
        }

        guard let previousLocation else { return nil }
        let timeDelta = location.timestamp.timeIntervalSince(previousLocation.timestamp)
        guard timeDelta > 0 else { return .stale }
        guard timeDelta <= maximumSampleAge else { return nil }

        let distance = location.distance(from: previousLocation)
        guard distance.isFinite else { return .inaccurate }
        let positionErrorAllowance = min(
            maximumPositionErrorAllowance,
            max(minimumPositionErrorAllowance, previousLocation.horizontalAccuracy + location.horizontalAccuracy)
        )
        let maximumPlausibleDistance = maximumPlausibleSpeedMetersPerSecond * timeDelta + positionErrorAllowance
        guard distance <= maximumPlausibleDistance else { return .implausible }

        if hasValidSpeed {
            let impliedSpeed = distance / timeDelta
            let speedMismatchAllowance = min(
                35,
                max(15, positionErrorAllowance / max(timeDelta, 1))
            )
            guard abs(location.speed - impliedSpeed) <= speedMismatchAllowance else { return .implausible }
        }

        return nil
    }
}

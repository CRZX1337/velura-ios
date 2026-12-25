import Foundation

enum AccelerationTestState: Equatable {
    case ready
    case waitingForMovement
    case timing
    case completed
}

struct AccelerationSample: Equatable {
    /// Monotonic seconds (system uptime), never wall-clock time, so a clock
    /// adjustment cannot stretch or rewind a timed run.
    let timestamp: TimeInterval
    let speedKmh: Double
    let speedAccuracyMetersPerSecond: Double

    init(
        timestamp: TimeInterval,
        speedKmh: Double,
        speedAccuracyMetersPerSecond: Double = 0
    ) {
        self.timestamp = timestamp
        self.speedKmh = speedKmh
        self.speedAccuracyMetersPerSecond = speedAccuracyMetersPerSecond
    }
}

enum AccelerationTimingOutcome: Equatable {
    case none
    case started(startedAt: TimeInterval)
    case completed(startedAt: TimeInterval, endedAt: TimeInterval, duration: TimeInterval)
    case interrupted
}

/// Maps wall-clock location timestamps from one callback batch onto the
/// monotonic uptime clock. Across callbacks only system uptime advances, so a
/// wall-clock jump cannot influence a timed run; within a batch the relative
/// spacing of the GPS timestamps is preserved.
enum AccelerationTimingClock {
    static func sampleTimes(
        locationTimestamps: [Date],
        callbackMonotonic: TimeInterval
    ) -> [TimeInterval] {
        guard let latest = locationTimestamps.max() else { return [] }
        return locationTimestamps.map { timestamp in
            let age = max(0, latest.timeIntervalSince(timestamp))
            return callbackMonotonic - age
        }
    }
}

/// Pure acceleration timing logic.
///
/// The timer never predicts a crossing from a single sample: it interpolates
/// both the launch (crossing the standstill threshold) and the target crossing
/// between consecutive GPS samples. A run is only valid while samples stay
/// fresh, continuous and accurate; a gap longer than `maximumSampleGap`, an
/// implausible sample or a speed-accuracy value above the timing threshold
/// interrupts the run instead of stretching the result.
struct AccelerationTimingMachine: Equatable {
    struct Configuration: Equatable {
        var startThresholdKmh: Double = 2
        var maximumSampleGap: TimeInterval = 2.5
        var maximumSpeedAccuracyMetersPerSecond: Double = 2.0
    }

    let configuration: Configuration

    private(set) var state: AccelerationTestState = .ready
    private(set) var canBeginAccelerationRun = false
    private(set) var runStartedAt: TimeInterval?
    private(set) var targetKmh: Double = 50

    private var previousSample: AccelerationSample?

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// Arms the timer. When a reliable fresh sample is available it can seed
    /// standstill detection so the next launch can interpolate from that
    /// exact sample.
    mutating func arm(targetKmh: Double, referenceSample: AccelerationSample?) {
        self.targetKmh = targetKmh
        state = .waitingForMovement
        runStartedAt = nil
        previousSample = nil
        canBeginAccelerationRun = false

        guard let referenceSample, isReliable(referenceSample) else { return }
        previousSample = referenceSample
        canBeginAccelerationRun = referenceSample.speedKmh < configuration.startThresholdKmh
    }

    mutating func reset() {
        state = .ready
        canBeginAccelerationRun = false
        runStartedAt = nil
        previousSample = nil
    }

    mutating func interrupt() {
        guard state == .waitingForMovement || state == .timing else { return }
        _ = interruptRun()
    }

    @discardableResult
    mutating func process(_ sample: AccelerationSample) -> AccelerationTimingOutcome {
        guard isReliable(sample) else {
            switch state {
            case .waitingForMovement, .timing:
                return interruptRun()
            case .ready, .completed:
                return .none
            }
        }

        guard state == .waitingForMovement || state == .timing else { return .none }
        if let previousSample, sample.timestamp <= previousSample.timestamp {
            return .none
        }

        switch state {
        case .waitingForMovement:
            return processWhileWaiting(sample)
        case .timing:
            return processWhileTiming(sample)
        case .ready, .completed:
            return .none
        }
    }

    private mutating func processWhileWaiting(_ sample: AccelerationSample) -> AccelerationTimingOutcome {
        let threshold = configuration.startThresholdKmh
        if sample.speedKmh < threshold {
            previousSample = sample
            canBeginAccelerationRun = true
            return .none
        }

        guard canBeginAccelerationRun, let previous = previousSample else {
            canBeginAccelerationRun = false
            previousSample = sample
            return .none
        }

        guard let startedAt = crossingTime(from: previous, to: sample, speedKmh: threshold) else {
            // We were armed, but lost the sample continuity needed to time the launch honestly.
            return interruptRun()
        }

        canBeginAccelerationRun = false
        runStartedAt = startedAt
        state = .timing
        previousSample = sample

        if sample.speedKmh >= targetKmh {
            return completeRun(from: previous, to: sample, startedAt: startedAt)
        }
        return .started(startedAt: startedAt)
    }

    private mutating func processWhileTiming(_ sample: AccelerationSample) -> AccelerationTimingOutcome {
        guard let previous = previousSample, let startedAt = runStartedAt else {
            return interruptRun()
        }

        let timeDelta = sample.timestamp - previous.timestamp
        guard timeDelta <= configuration.maximumSampleGap else {
            return interruptRun()
        }

        guard sample.speedKmh >= targetKmh else {
            previousSample = sample
            return .none
        }
        return completeRun(from: previous, to: sample, startedAt: startedAt)
    }

    private mutating func completeRun(
        from start: AccelerationSample,
        to end: AccelerationSample,
        startedAt: TimeInterval
    ) -> AccelerationTimingOutcome {
        guard let endedAt = crossingTime(from: start, to: end, speedKmh: targetKmh) else {
            return interruptRun()
        }

        let duration = max(0, endedAt - startedAt)
        state = .completed
        canBeginAccelerationRun = false
        runStartedAt = nil
        previousSample = end
        return .completed(startedAt: startedAt, endedAt: endedAt, duration: duration)
    }

    /// Linearly interpolates when the speed curve crossed `threshold` between
    /// two consecutive samples. Returns nil when the interval is unusable.
    private func crossingTime(
        from start: AccelerationSample,
        to end: AccelerationSample,
        speedKmh threshold: Double
    ) -> TimeInterval? {
        let timeDelta = end.timestamp - start.timestamp
        guard timeDelta > 0, timeDelta <= configuration.maximumSampleGap else { return nil }
        guard end.speedKmh >= threshold else { return nil }
        if start.speedKmh >= threshold { return start.timestamp }

        let speedDelta = end.speedKmh - start.speedKmh
        guard speedDelta > 0, speedDelta.isFinite else { return nil }
        let fraction = (threshold - start.speedKmh) / speedDelta
        guard fraction.isFinite else { return nil }
        return start.timestamp + timeDelta * min(max(fraction, 0), 1)
    }

    private func isReliable(_ sample: AccelerationSample) -> Bool {
        sample.speedKmh.isFinite
            && sample.speedKmh >= 0
            && sample.speedAccuracyMetersPerSecond.isFinite
            && sample.speedAccuracyMetersPerSecond >= 0
            && sample.speedAccuracyMetersPerSecond <= configuration.maximumSpeedAccuracyMetersPerSecond
    }

    private mutating func interruptRun() -> AccelerationTimingOutcome {
        state = .ready
        canBeginAccelerationRun = false
        runStartedAt = nil
        previousSample = nil
        return .interrupted
    }
}

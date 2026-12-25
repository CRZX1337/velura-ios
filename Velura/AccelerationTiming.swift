import Foundation

enum AccelerationTestState: Equatable {
    case ready
    case waitingForMovement
    case timing
    case completed
}

struct AccelerationSample: Equatable {
    let timestamp: Date
    let speedKmh: Double
}

enum AccelerationTimingOutcome: Equatable {
    case none
    case started(startedAt: Date)
    case completed(startedAt: Date, endedAt: Date, duration: TimeInterval)
    case interrupted
}

/// Pure acceleration timing logic.
///
/// The timer never predicts a crossing from a single sample: it interpolates
/// both the launch (crossing the standstill threshold) and the target crossing
/// between consecutive GPS samples. A run is only valid while samples stay
/// fresh and continuous; a gap longer than `maximumSampleGap` interrupts it
/// instead of stretching the result across missing data.
struct AccelerationTimingMachine: Equatable {
    struct Configuration: Equatable {
        var startThresholdKmh: Double = 2
        var maximumSampleGap: TimeInterval = 2.5
    }

    let configuration: Configuration

    private(set) var state: AccelerationTestState = .ready
    private(set) var canBeginAccelerationRun = false
    private(set) var runStartedAt: Date?
    private(set) var targetKmh: Double = 50

    private var previousSample: AccelerationSample?

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// Arms the timer. When a fresh sample is available it can seed standstill
    /// detection so the next launch can interpolate from that exact sample.
    mutating func arm(targetKmh: Double, referenceSample: AccelerationSample?) {
        self.targetKmh = targetKmh
        state = .waitingForMovement
        runStartedAt = nil
        previousSample = nil
        canBeginAccelerationRun = false

        guard let referenceSample,
              referenceSample.speedKmh.isFinite,
              referenceSample.speedKmh >= 0 else { return }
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
        guard sample.speedKmh.isFinite, sample.speedKmh >= 0 else {
            switch state {
            case .waitingForMovement, .timing:
                return interruptRun()
            case .ready, .completed:
                return .none
            }
        }

        switch state {
        case .ready, .completed:
            return .none
        case .waitingForMovement:
            return processWhileWaiting(sample)
        case .timing:
            return processWhileTiming(sample)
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

        let timeDelta = sample.timestamp.timeIntervalSince(previous.timestamp)
        guard timeDelta > 0 else { return .none }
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
        startedAt: Date
    ) -> AccelerationTimingOutcome {
        guard let endedAt = crossingTime(from: start, to: end, speedKmh: targetKmh) else {
            return interruptRun()
        }

        let duration = max(0, endedAt.timeIntervalSince(startedAt))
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
    ) -> Date? {
        let timeDelta = end.timestamp.timeIntervalSince(start.timestamp)
        guard timeDelta > 0, timeDelta <= configuration.maximumSampleGap else { return nil }
        guard end.speedKmh >= threshold else { return nil }
        if start.speedKmh >= threshold { return start.timestamp }

        let speedDelta = end.speedKmh - start.speedKmh
        guard speedDelta > 0, speedDelta.isFinite else { return nil }
        let fraction = (threshold - start.speedKmh) / speedDelta
        guard fraction.isFinite else { return nil }
        return start.timestamp.addingTimeInterval(timeDelta * min(max(fraction, 0), 1))
    }

    private mutating func interruptRun() -> AccelerationTimingOutcome {
        state = .ready
        canBeginAccelerationRun = false
        runStartedAt = nil
        previousSample = nil
        return .interrupted
    }
}

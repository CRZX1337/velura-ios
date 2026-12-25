import Foundation

/// Why GPS is running. Fixed for the lifetime of a session.
enum SessionOrigin: Equatable {
    case drive
    case accelerationTest
}

/// The single source of truth for session lifecycle.
///
/// A drive owns a resumable, persistable draft. An acceleration test only
/// borrows GPS: it never creates a drive draft, writes the route journal, or
/// starts a Live Activity, and it can never transition into `finishing`/`paused`.
enum SessionPhase: Equatable {
    case idle
    case authorizing(SessionOrigin, resumingDrive: Bool)
    case active(SessionOrigin)
    case paused
    case finishing
    case recovering

    var isGPSStreaming: Bool {
        if case .active(_) = self { return true }
        return false
    }

    var activeOrigin: SessionOrigin? {
        if case .active(let origin) = self { return origin }
        return nil
    }

    /// True whenever a drive draft exists and can be resumed, finished, or reset.
    var hasDriveDraft: Bool {
        switch self {
        case .active(.drive), .paused, .finishing, .recovering:
            return true
        case .authorizing(let origin, let resumingDrive):
            // A paused draft keeps existing while permission to resume it is pending.
            return origin == .drive && resumingDrive
        case .idle, .active(.accelerationTest):
            return false
        }
    }

    var authorizationOrigin: SessionOrigin? {
        if case .authorizing(let origin, _) = self { return origin }
        return nil
    }
}

enum SessionRequestDecision: Equatable {
    case proceed(SessionOrigin)
    case chooseRecovery
    case ignore
}

enum SessionBeginOutcome: Equatable {
    case startedNew(SessionOrigin)
    case resumedDrive
}

/// Pure lifecycle machine. It owns no GPS, persistence or timers, so every
/// transition below is testable without Apple frameworks.
struct DriveSessionMachine: Equatable {
    private(set) var phase: SessionPhase = .idle

    var isGPSStreaming: Bool { phase.isGPSStreaming }
    var isDriveActive: Bool { phase == .active(.drive) }
    var hasDriveDraft: Bool { phase.hasDriveDraft }
    var isFinishingDrive: Bool { phase == .finishing }
    var isRecoveringDrive: Bool { phase == .recovering }
    var isTestSessionActive: Bool { phase == .active(.accelerationTest) }
    var authorizationOrigin: SessionOrigin? { phase.authorizationOrigin }

    /// Resolves a user request to start (or resume) a session.
    /// Does not mutate state; the caller asks for authorization or begins next.
    func requestStart(_ origin: SessionOrigin) -> SessionRequestDecision {
        switch phase {
        case .recovering:
            return .chooseRecovery
        case .idle:
            return .proceed(origin)
        case .paused:
            return origin == .drive ? .proceed(.drive) : .ignore
        case .authorizing(_, _), .active(_), .finishing:
            return .ignore
        }
    }

    /// Records that the OS permission prompt is now in flight.
    mutating func waitForAuthorization(_ origin: SessionOrigin) {
        switch phase {
        case .idle:
            phase = .authorizing(origin, resumingDrive: false)
        case .paused where origin == .drive:
            phase = .authorizing(.drive, resumingDrive: true)
        default:
            break
        }
    }

    /// Restores the pre-request state after the user denies or restricts access.
    mutating func authorizationDenied() {
        guard case .authorizing(_, let resumingDrive) = phase else { return }
        phase = resumingDrive ? .paused : .idle
    }

    /// Transitions to an active session and reports whether a drive draft was resumed.
    mutating func begin(_ origin: SessionOrigin) -> SessionBeginOutcome? {
        let isResumingDrive: Bool
        switch phase {
        case .idle:
            isResumingDrive = false
        case .authorizing(let pendingOrigin, let resumingDrive):
            guard pendingOrigin == origin else { return nil }
            isResumingDrive = resumingDrive && origin == .drive
        case .paused:
            guard origin == .drive else { return nil }
            isResumingDrive = true
        case .active(_), .finishing, .recovering:
            return nil
        }
        phase = .active(origin)
        return (origin == .drive && isResumingDrive) ? .resumedDrive : .startedNew(origin)
    }

    @discardableResult
    mutating func pauseDrive() -> Bool {
        guard phase == .active(.drive) else { return false }
        phase = .paused
        return true
    }

    @discardableResult
    mutating func beginFinishingDrive() -> Bool {
        guard phase.hasDriveDraft, phase != .finishing else { return false }
        phase = .finishing
        return true
    }

    mutating func failFinishingDrive() {
        guard phase == .finishing else { return }
        phase = .paused
    }

    /// A drive interrupted by something outside the user's control (for example
    /// revoked location permission) requires an explicit Resume/Finish choice.
    mutating func interruptActiveDrive() {
        guard phase == .active(.drive) else { return }
        phase = .recovering
    }

    /// Called after restoring an active-drive snapshot from disk.
    mutating func restoreDriveForRecovery() {
        phase = .recovering
    }

    /// Clears the explicit recovery gate so a normal Start/Resume can proceed.
    mutating func leaveRecoveryForResume() {
        guard phase == .recovering else { return }
        phase = .paused
    }

    mutating func reset() {
        phase = .idle
    }
}

import ActivityKit
import Foundation
import OSLog
import UIKit

@MainActor
final class DriveLiveActivityController {
    static let shared = DriveLiveActivityController()

    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.velura.app", category: "LiveActivity")
    private let minimumUpdateInterval: TimeInterval = 4
    private let activeContentStaleAfter: TimeInterval = 15
    private let completedDismissalDelay: TimeInterval = 10
    private var activity: Activity<VeluraDriveActivityAttributes>?
    private var currentDriveID: UUID?
    private var requestAttempted = false
    private var requestInFlightDriveIDs: Set<UUID> = []
    private var pendingEndingStates: [UUID: VeluraDriveActivityAttributes.ContentState] = [:]
    private var isDismissedForCurrentDrive = false
    private var lastSubmittedAt = Date.distantPast
    private var pendingState: VeluraDriveActivityAttributes.ContentState?
    private var updateTask: Task<Void, Never>?
    private var activityStateTask: Task<Void, Never>?

    private init() { }

    func reconcile(
        activeDriveID: UUID?,
        state: VeluraDriveActivityAttributes.ContentState?,
        completedDrives: [DriveRecord]
    ) {
        updateTask?.cancel()
        updateTask = nil
        activityStateTask?.cancel()
        activityStateTask = nil
        activity = nil
        currentDriveID = activeDriveID
        requestAttempted = false
        isDismissedForCurrentDrive = false
        pendingState = nil
        lastSubmittedAt = .distantPast
        pendingEndingStates = pendingEndingStates.filter { requestInFlightDriveIDs.contains($0.key) }

        let completedDrivesByID = Dictionary(uniqueKeysWithValues: completedDrives.map { ($0.id, $0) })
        let existingActivities = Activity<VeluraDriveActivityAttributes>.activities
        let liveActivities = existingActivities.filter { $0.activityState == .active || $0.activityState == .stale }
        let matchingActivity = activeDriveID.flatMap { driveID in
            liveActivities.first { $0.attributes.driveID == driveID }
        }

        for existingActivity in liveActivities {
            if existingActivity.id == matchingActivity?.id { continue }

            if let activeDriveID, existingActivity.attributes.driveID == activeDriveID {
                endImmediately(existingActivity)
            } else if let completedDrive = completedDrivesByID[existingActivity.attributes.driveID] {
                end(existingActivity, with: completedState(from: existingActivity.content.state, drive: completedDrive))
            } else {
                endImmediately(existingActivity)
            }
        }

        guard let activeDriveID else { return }
        if let matchingActivity {
            activity = matchingActivity
            observeActivityState(of: matchingActivity, driveID: activeDriveID)
            if let state {
                scheduleUpdate(state, immediately: true)
            }
        } else {
            isDismissedForCurrentDrive = existingActivities.contains {
                $0.attributes.driveID == activeDriveID && $0.activityState == .dismissed
            }
        }
    }

    func startOrUpdate(
        driveID: UUID,
        startedAt: Date,
        state: VeluraDriveActivityAttributes.ContentState,
        allowRequest: Bool = true
    ) {
        if currentDriveID != driveID {
            guard UIApplication.shared.applicationState == .active else { return }
            updateTask?.cancel()
            updateTask = nil
            activityStateTask?.cancel()
            activityStateTask = nil
            activity = nil
            pendingState = nil
            currentDriveID = driveID
            requestAttempted = false
            isDismissedForCurrentDrive = false
            lastSubmittedAt = .distantPast
        }

        guard currentDriveID == driveID, !isDismissedForCurrentDrive else { return }

        if let activity, activity.attributes.driveID == driveID {
            scheduleUpdate(state, immediately: false)
            return
        }

        if let existingActivity = Activity<VeluraDriveActivityAttributes>.activities.first(where: {
            $0.attributes.driveID == driveID && ($0.activityState == .active || $0.activityState == .stale)
        }) {
            activity = existingActivity
            observeActivityState(of: existingActivity, driveID: driveID)
            scheduleUpdate(state, immediately: true)
            return
        }

        if requestInFlightDriveIDs.contains(driveID) {
            pendingState = state
            return
        }

        guard allowRequest,
              !requestAttempted,
              ActivityAuthorizationInfo().areActivitiesEnabled,
              UIApplication.shared.applicationState == .active else { return }

        requestAttempted = true
        requestInFlightDriveIDs.insert(driveID)
        let attributes = VeluraDriveActivityAttributes(driveID: driveID, startedAt: startedAt)
        let initialContent = activityContent(for: state)

        Task { [weak self] in
            do {
                let requestedActivity = try Activity.request(
                    attributes: attributes,
                    content: initialContent,
                    pushType: nil
                )
                guard let self else {
                    await requestedActivity.end(nil, dismissalPolicy: .immediate)
                    return
                }
                self.requestInFlightDriveIDs.remove(driveID)

                guard self.currentDriveID == driveID, !self.isDismissedForCurrentDrive else {
                    if let finalState = self.pendingEndingStates.removeValue(forKey: driveID) {
                        await requestedActivity.end(
                            ActivityContent(state: finalState, staleDate: nil),
                            dismissalPolicy: .after(Date().addingTimeInterval(self.completedDismissalDelay))
                        )
                    } else {
                        await requestedActivity.end(nil, dismissalPolicy: .immediate)
                    }
                    return
                }

                self.activity = requestedActivity
                self.lastSubmittedAt = Date()
                self.observeActivityState(of: requestedActivity, driveID: driveID)
                if let latestState = self.pendingState {
                    self.pendingState = nil
                    self.scheduleUpdate(latestState, immediately: true)
                }
            } catch {
                self?.requestInFlightDriveIDs.remove(driveID)
                self?.pendingEndingStates.removeValue(forKey: driveID)
                self?.logger.error("Could not start the drive Live Activity: \(String(describing: error), privacy: .public)")
            }
        }
    }

    func update(driveID: UUID, state: VeluraDriveActivityAttributes.ContentState) {
        guard currentDriveID == driveID, !isDismissedForCurrentDrive else { return }
        scheduleUpdate(state, immediately: false)
    }

    func end(driveID: UUID, state: VeluraDriveActivityAttributes.ContentState) {
        let isCurrentDrive = currentDriveID == driveID
        if isCurrentDrive {
            updateTask?.cancel()
            updateTask = nil
            pendingState = nil
            currentDriveID = nil
            requestAttempted = false
            isDismissedForCurrentDrive = false
        }

        let matchingActivity = activity.flatMap { $0.attributes.driveID == driveID ? $0 : nil }
            ?? Activity<VeluraDriveActivityAttributes>.activities.first {
                $0.attributes.driveID == driveID && ($0.activityState == .active || $0.activityState == .stale)
            }

        guard let matchingActivity else {
            if requestInFlightDriveIDs.contains(driveID) {
                pendingEndingStates[driveID] = state
            } else {
                pendingEndingStates.removeValue(forKey: driveID)
            }
            if isCurrentDrive {
                activity = nil
                activityStateTask?.cancel()
                activityStateTask = nil
            }
            return
        }

        if isCurrentDrive {
            activity = nil
            activityStateTask?.cancel()
            activityStateTask = nil
        }

        let hasPendingRequest = requestInFlightDriveIDs.contains(driveID)
        if hasPendingRequest {
            pendingEndingStates[driveID] = state
        }
        let finalContent = ActivityContent(state: state, staleDate: nil)
        let dismissalDate = Date().addingTimeInterval(completedDismissalDelay)
        Task { [weak self] in
            await matchingActivity.end(
                finalContent,
                dismissalPolicy: .after(dismissalDate)
            )
            if !hasPendingRequest {
                self?.pendingEndingStates.removeValue(forKey: driveID)
            }
        }
    }

    private func activityContent(
        for state: VeluraDriveActivityAttributes.ContentState
    ) -> ActivityContent<VeluraDriveActivityAttributes.ContentState> {
        // Only a running drive is expected to keep refreshing. Paused and
        // completed drives stay valid without the system flagging them stale.
        let staleDate = (state.isRunning && !state.isEnded)
            ? Date().addingTimeInterval(activeContentStaleAfter)
            : nil
        return ActivityContent(state: state, staleDate: staleDate)
    }

    private func endImmediately(_ activity: Activity<VeluraDriveActivityAttributes>) {
        Task {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private func end(
        _ activity: Activity<VeluraDriveActivityAttributes>,
        with state: VeluraDriveActivityAttributes.ContentState
    ) {
        let dismissalDate = Date().addingTimeInterval(completedDismissalDelay)
        Task {
            await activity.end(
                ActivityContent(state: state, staleDate: nil),
                dismissalPolicy: .after(dismissalDate)
            )
        }
    }

    private func completedState(
        from currentState: VeluraDriveActivityAttributes.ContentState,
        drive: DriveRecord
    ) -> VeluraDriveActivityAttributes.ContentState {
        var state = currentState
        state.speedKmh = 0
        state.elapsedSeconds = drive.duration
        state.distanceKm = drive.distanceKm
        state.topSpeedKmh = drive.topSpeedKmh
        state.updatedAt = .now
        state.isRunning = false
        state.isEnded = true
        return state
    }

    private func scheduleUpdate(_ state: VeluraDriveActivityAttributes.ContentState, immediately: Bool) {
        pendingState = state
        guard activity != nil else { return }

        let remaining = minimumUpdateInterval - Date().timeIntervalSince(lastSubmittedAt)
        if immediately || remaining <= 0 {
            updateTask?.cancel()
            updateTask = nil
            submitPendingUpdate()
        } else if updateTask == nil {
            let delay = UInt64(remaining * 1_000_000_000)
            updateTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled else { return }
                self?.submitPendingUpdate()
            }
        }
    }

    private func submitPendingUpdate() {
        updateTask = nil
        guard let activity, let state = pendingState else { return }
        pendingState = nil
        lastSubmittedAt = Date()
        let content = activityContent(for: state)
        Task { [weak self] in
            guard let self, self.activity?.id == activity.id else { return }
            await activity.update(content)
        }
    }

    private func observeActivityState(of activity: Activity<VeluraDriveActivityAttributes>, driveID: UUID) {
        activityStateTask?.cancel()
        activityStateTask = Task { [weak self] in
            for await state in activity.activityStateUpdates {
                guard !Task.isCancelled else { return }
                guard state == .dismissed || state == .ended else { continue }
                guard let self, self.currentDriveID == driveID else { return }
                self.isDismissedForCurrentDrive = true
                self.activity = nil
                self.pendingState = nil
                self.updateTask?.cancel()
                self.updateTask = nil
                self.activityStateTask = nil
                self.lastSubmittedAt = .distantPast
                return
            }
        }
    }
}

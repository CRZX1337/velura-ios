import Foundation
import Testing

#if canImport(FoundationXML)
import FoundationXML
#endif
@testable import VeluraCore

// Portable mirror of the device-side suite (VeluraTests.swift). These tests cover the
// slice of Velura that has no Apple-only dependency, so they also run on Windows/Linux.

struct PortableLogicTests {
    @Test func migratesLegacyDriveHistoryToVersionedFiles() throws {
        let (root, defaults, suiteName) = temporaryHistoryStorage()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: root)
        }

        let route = [DriveRoutePoint(latitude: 37, longitude: -122, timestamp: Date(timeIntervalSince1970: 1_000))]
        let drive = DriveRecord(date: Date(timeIntervalSince1970: 900), duration: 60, distanceKm: 2, topSpeedKmh: 50, routeCoordinates: route)
        let legacyData = try JSONEncoder().encode([drive])
        defaults.set(legacyData, forKey: DriveHistoryFileStorage.legacyStorageKey)

        let storage = DriveHistoryFileStorage(baseDirectoryURL: root, defaults: defaults)
        let result = storage.load()

        #expect(result.errorMessage == nil)
        #expect(result.drives == [drive])
        #expect(defaults.data(forKey: DriveHistoryFileStorage.legacyStorageKey) == nil)
        let recordURL = storage.recordFileURL(for: drive.id)
        #expect(recordURL.map { FileManager.default.fileExists(atPath: $0.path) } == true)
    }

    @Test func persistsAndDeletesDriveFilesWithoutLosingRoutes() throws {
        let (root, defaults, suiteName) = temporaryHistoryStorage()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: root)
        }

        let route = [DriveRoutePoint(latitude: 37, longitude: -122, timestamp: Date(timeIntervalSince1970: 1_000))]
        let drive = DriveRecord(date: Date(timeIntervalSince1970: 900), duration: 60, distanceKm: 2, topSpeedKmh: 50, routeCoordinates: route)
        let storage = DriveHistoryFileStorage(baseDirectoryURL: root, defaults: defaults)
        try storage.upsert(drive)
        #expect(storage.load().drives == [drive])

        try storage.delete(drive.id)
        #expect(storage.load().drives.isEmpty)
    }

    @Test func exportsValidGPXWithCoordinatesTimestampsElevationAndSpeedExtensions() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let route = [
            DriveRoutePoint(latitude: 48.137154, longitude: 11.576124, timestamp: start, segmentIndex: 0, speedKmh: 36, altitudeMeters: 520.5, verticalAccuracy: 6),
            DriveRoutePoint(latitude: 48.138000, longitude: 11.577200, timestamp: start.addingTimeInterval(10), segmentIndex: 0, speedKmh: 72, altitudeMeters: 524.0, verticalAccuracy: 40),
            DriveRoutePoint(latitude: 48.139000, longitude: 11.578500, timestamp: start.addingTimeInterval(30), segmentIndex: 1, speedKmh: 108, altitudeMeters: nil, verticalAccuracy: nil),
        ]
        let drive = DriveRecord(date: start, duration: 30, distanceKm: 0.4, topSpeedKmh: 108, routeCoordinates: route)
        let xml = try GPXExporter.makeGPXString(for: drive, trackName: "Test & <Route> \"1\"")

        #expect(xml.contains(#"<?xml version="1.0" encoding="UTF-8"?>"#))
        #expect(xml.contains(#"<gpx version="1.1""#))
        #expect(xml.contains("Test &amp; &lt;Route&gt; &quot;1&quot;"))
        #expect(xml.contains(#"lat="48.1371540" lon="11.5761240""#))
        #expect(xml.contains("<ele>520.50</ele>"))
        #expect(!xml.contains("<ele>524.00</ele>"))
        #expect(xml.contains("<velura:speedKmh>36.00</velura:speedKmh>"))
        #expect(xml.contains("<velura:speedMps>10.000</velura:speedMps>"))

        let validator = GPXXMLValidator()
        #expect(validator.parse(xml: xml))
        #expect(validator.trackSegmentCount == 2)
        #expect(validator.trackPointCount == 3)
    }

    @Test func rejectsGPXExportForEmptyOrInvalidRoutes() {
        let emptyDrive = DriveRecord(date: Date(timeIntervalSince1970: 1_000), duration: 60, distanceKm: 1, topSpeedKmh: 50, routeCoordinates: [])
        #expect(throws: GPXExportError.emptyRoute) {
            _ = try GPXExporter.makeGPXString(for: emptyDrive)
        }

        let invalidDrive = DriveRecord(
            date: Date(timeIntervalSince1970: 1_000),
            duration: 60,
            distanceKm: 1,
            topSpeedKmh: 50,
            routeCoordinates: [DriveRoutePoint(latitude: 120, longitude: 200, timestamp: Date(timeIntervalSince1970: 1_000))]
        )
        #expect(throws: GPXExportError.noValidCoordinates) {
            _ = try GPXExporter.makeGPXString(for: invalidDrive)
        }
    }

    @Test func generatesDeterministicGPXFilenameWithDateAndTime() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let drive = DriveRecord(date: date, duration: 60, distanceKm: 1, topSpeedKmh: 50)
        let filename = GPXExporter.suggestedFilename(for: drive, timeZone: TimeZone(secondsFromGMT: 0)!)
        #expect(filename == "Velura-Drive-2023-11-14_22-13-20.gpx")
    }

    @Test func aggregatesInsightsAcrossPeriodsAndTimezonesAndComputesElevation() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 3600)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 18, hour: 15, minute: 0))!
        let mondayDriveDate = calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 9, minute: 0))!
        let lastWeekDate = calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 12, minute: 0))!

        let elevationRoute = [
            DriveRoutePoint(latitude: 48.0, longitude: 11.0, timestamp: now, altitudeMeters: 500, verticalAccuracy: 5),
            DriveRoutePoint(latitude: 48.002, longitude: 11.0, timestamp: now.addingTimeInterval(10), altitudeMeters: 501, verticalAccuracy: 5),
            DriveRoutePoint(latitude: 48.004, longitude: 11.0, timestamp: now.addingTimeInterval(20), altitudeMeters: 520, verticalAccuracy: 5),
            DriveRoutePoint(latitude: 48.006, longitude: 11.0, timestamp: now.addingTimeInterval(30), altitudeMeters: 510, verticalAccuracy: 5),
            DriveRoutePoint(latitude: 48.008, longitude: 11.0, timestamp: now.addingTimeInterval(40), altitudeMeters: 900, verticalAccuracy: 80),
        ]

        let todayDrive = DriveRecord(date: now.addingTimeInterval(-1_800), duration: 1_800, movingDuration: 1_500, distanceKm: 30, topSpeedKmh: 110, routeCoordinates: elevationRoute)
        let mondayDrive = DriveRecord(date: mondayDriveDate, duration: 3_600, movingDuration: 3_000, distanceKm: 60, topSpeedKmh: 130)
        let oldDrive = DriveRecord(date: lastWeekDate, duration: 1_200, distanceKm: 15, topSpeedKmh: 80)

        let allDrives = [todayDrive, mondayDrive, oldDrive]
        #expect(DrivingInsightsCalculator.drives(in: .today, from: allDrives, now: now, calendar: calendar).count == 1)
        let weekFiltered = DrivingInsightsCalculator.drives(in: .week, from: allDrives, now: now, calendar: calendar)
        #expect(weekFiltered.count == 2)

        let weekSummary = DrivingInsightsCalculator.summarize(drives: weekFiltered)
        #expect(weekSummary.driveCount == 2)
        #expect(weekSummary.totalDistanceKm == 90)
        #expect(weekSummary.totalDuration == 5_400)
        #expect(weekSummary.movingDuration == 4_500)
        #expect(weekSummary.hasMovingDurationData)
        #expect(abs(weekSummary.averageSpeedKmh - 60) < 0.01)
        #expect(abs((weekSummary.movingAverageSpeedKmh ?? 0) - 72) < 0.01)
        #expect(weekSummary.topSpeedKmh == 130)
        #expect(weekSummary.elevationGainMeters == 20)
        #expect(weekSummary.elevationLossMeters == 10)

        let weekBuckets = DrivingInsightsCalculator.buckets(for: .week, drives: weekFiltered, now: now, calendar: calendar)
        #expect(weekBuckets.count == 7)
        #expect(weekBuckets[0].distanceKm == 60)
        #expect(weekBuckets[2].distanceKm == 30)
        #expect(weekBuckets[2].isCurrent)
    }

    @Test func decodesLegacyDriveRecordAndMetadataWithoutNewOptionalFields() throws {
        let legacyRecordJSON = """
        {
          "id": "11111111-2222-3333-4444-555555555555",
          "date": 1000,
          "duration": 120,
          "distanceKm": 2.4,
          "topSpeedKmh": 65,
          "routeCoordinates": [
            { "latitude": 48.1, "longitude": 11.5, "timestamp": 1000, "segmentIndex": 0 }
          ],
          "interruptionGaps": []
        }
        """
        let decoded = try JSONDecoder().decode(DriveRecord.self, from: Data(legacyRecordJSON.utf8))
        #expect(decoded.movingDuration == nil)
        #expect(decoded.pausedDuration == nil)
        #expect(decoded.routeCoordinates.first?.speedKmh == nil)
        #expect(decoded.routeCoordinates.first?.altitudeMeters == nil)
        #expect(abs(decoded.averageSpeedKmh - 72) < 0.01)
        #expect(decoded.movingAverageSpeedKmh == nil)
    }

    @Test func distinguishesTotalAndMovingAveragesForMixedLegacyHistory() {
        // New drive: 30 km in 1,500 s moving (36 min) and 1,800 s elapsed (30 min).
        let newDrive = DriveRecord(
            date: Date(timeIntervalSince1970: 2_000),
            duration: 1_800,
            movingDuration: 1_500,
            distanceKm: 30,
            topSpeedKmh: 110
        )
        // Legacy drive without movingDuration: 15 km in 1,200 s elapsed.
        let legacyDrive = DriveRecord(
            date: Date(timeIntervalSince1970: 1_000),
            duration: 1_200,
            distanceKm: 15,
            topSpeedKmh: 80
        )

        #expect(abs(newDrive.averageSpeedKmh - 60) < 0.01)
        #expect(abs((newDrive.movingAverageSpeedKmh ?? 0) - 72) < 0.01)
        #expect(abs(legacyDrive.averageSpeedKmh - 45) < 0.01)
        #expect(legacyDrive.movingAverageSpeedKmh == nil)

        let summary = DrivingInsightsCalculator.summarize(drives: [newDrive, legacyDrive])
        // Total average: 45 km / 3,000 s = 54 km/h.
        #expect(abs(summary.averageSpeedKmh - 54) < 0.01)
        // Moving average only uses the drive that recorded moving time:
        // 30 km / 1,500 s = 72 km/h, never 45 km / 1,500 s.
        #expect(abs((summary.movingAverageSpeedKmh ?? 0) - 72) < 0.01)
        #expect(summary.hasMovingDurationData)
        #expect(summary.movingDuration == 1_500)

        let legacySummary = DrivingInsightsCalculator.summarize(drives: [legacyDrive])
        #expect(abs(legacySummary.averageSpeedKmh - 45) < 0.01)
        #expect(legacySummary.movingAverageSpeedKmh == nil)
        #expect(!legacySummary.hasMovingDurationData)
    }

    @Test func metricsHandleZeroDurationZeroDistanceAndInvalidValues() {
        let emptyDrive = DriveRecord(
            date: Date(timeIntervalSince1970: 3_000),
            duration: 0,
            movingDuration: 0,
            distanceKm: 0,
            topSpeedKmh: 0
        )
        #expect(emptyDrive.averageSpeedKmh == 0)
        #expect(emptyDrive.movingAverageSpeedKmh == nil)

        let stoppedDrive = DriveRecord(
            date: Date(timeIntervalSince1970: 3_100),
            duration: 600,
            movingDuration: 0,
            distanceKm: 0,
            topSpeedKmh: 0
        )
        #expect(stoppedDrive.averageSpeedKmh == 0)
        #expect(stoppedDrive.movingAverageSpeedKmh == nil)

        let summary = DrivingInsightsCalculator.summarize(drives: [emptyDrive, stoppedDrive])
        #expect(summary.averageSpeedKmh == 0)
        #expect(summary.movingAverageSpeedKmh == nil)
        #expect(summary.hasMovingDurationData == false)

        #expect(DriveMetrics.totalAverageSpeedKmh(distanceKm: 10, duration: 0) == 0)
        #expect(DriveMetrics.totalAverageSpeedKmh(distanceKm: 10, duration: .nan) == 0)
        #expect(DriveMetrics.movingAverageSpeedKmh(distanceKm: 10, movingDuration: nil) == nil)
        #expect(DriveMetrics.movingAverageSpeedKmh(distanceKm: 10, movingDuration: 0) == nil)
        #expect(DriveMetrics.movingAverageSpeedKmh(distanceKm: 0, movingDuration: 60) == nil)
    }

    @Test func recorderAccumulatesDistanceMovingTimeRouteAndGaps() {
        var recorder = DriveSessionRecorder()
        let start = Date(timeIntervalSince1970: 10_000)
        let sample1 = DriveRecordingSample(
            latitude: 48.1370,
            longitude: 11.5760,
            timestamp: start,
            horizontalAccuracy: 5,
            speedKmh: 36,
            altitudeMeters: 520,
            verticalAccuracy: 5
        )
        let firstOutcome = recorder.record(sample1)
        #expect(firstOutcome.appendedRoutePoint != nil)
        #expect(recorder.distanceKm == 0)
        #expect(recorder.movingSeconds == 0)
        #expect(recorder.topSpeedKmh == 36)
        #expect(recorder.routeCoordinates.count == 1)

        // After a 10 s gap (> 5 s maximum) the recorder closes a gap and starts
        // a new segment without counting the jump as distance or moving time.
        let farAway = DriveRecordingSample(
            latitude: 48.1470,
            longitude: 11.5860,
            timestamp: start.addingTimeInterval(10),
            horizontalAccuracy: 5,
            speedKmh: 50,
            altitudeMeters: 530,
            verticalAccuracy: 5
        )
        let gapOutcome = recorder.record(farAway)
        #expect(gapOutcome.completedGap)
        #expect(recorder.distanceKm == 0)
        #expect(recorder.movingSeconds == 0)
        #expect(recorder.routeSegmentIndex == 1)
        #expect(recorder.interruptionGaps.count == 1)
        #expect(recorder.routeCoordinates.last?.segmentIndex == 1)

        // Normal 1 Hz samples accumulate distance and moving time.
        let next = DriveRecordingSample(
            latitude: 48.1473,
            longitude: 11.5860,
            timestamp: start.addingTimeInterval(11),
            horizontalAccuracy: 5,
            speedKmh: 108,
            altitudeMeters: 532,
            verticalAccuracy: 5
        )
        _ = recorder.record(next)
        #expect(recorder.distanceKm > 0.03)
        #expect(abs(recorder.movingSeconds - 1) < 0.001)
        #expect(recorder.topSpeedKmh == 108)
        #expect(recorder.routeCoordinates.last?.speedKmh == 108)
        #expect(recorder.routeCoordinates.last?.altitudeMeters == 532)
        #expect(recorder.routeCoordinates.count >= 2)

        let record = recorder.makeDriveRecord(
            id: UUID(),
            date: start,
            duration: 12,
            pausedDuration: nil
        )
        #expect(record.distanceKm == recorder.distanceKm)
        #expect(record.movingDuration == recorder.movingSeconds)
        #expect(record.routeCoordinates.count >= 2)
        #expect(record.interruptionGaps.count == 1)
        #expect(abs((record.movingAverageSpeedKmh ?? 0) - record.distanceKm * 3_600) < 0.001)
    }

    @Test func recorderDoesNotCountStoppedSamplesAsMovingTime() {
        var recorder = DriveSessionRecorder()
        let start = Date(timeIntervalSince1970: 20_000)
        // Stationary samples with zero reported speed and no displacement.
        for index in 0...3 {
            _ = recorder.record(
                DriveRecordingSample(
                    latitude: 48.1370,
                    longitude: 11.5760,
                    timestamp: start.addingTimeInterval(Double(index)),
                    horizontalAccuracy: 5,
                    speedKmh: 0
                )
            )
        }
        #expect(recorder.distanceKm < 0.000_001)
        #expect(recorder.movingSeconds == 0)
        #expect(recorder.topSpeedKmh == 0)
        #expect(recorder.routeCoordinates.count == 1)

        let drive = recorder.makeDriveRecord(
            id: UUID(),
            date: start,
            duration: 3,
            pausedDuration: 0
        )
        #expect(drive.movingDuration == nil)
        #expect(drive.movingAverageSpeedKmh == nil)
        #expect(drive.averageSpeedKmh == 0)
    }

    @Test func checkpointsActiveRouteIncrementallyAndRestoresIt() throws {
        let (root, defaults, suiteName) = temporaryHistoryStorage()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: root)
        }

        let sessionID = UUID()
        let base = Date(timeIntervalSince1970: 5_000)
        let storage = ActiveDriveFileStorage(baseDirectoryURL: root)
        try storage.save(activeMetadata(sessionID: sessionID, routePointCount: 0, at: base))

        let points = [
            DriveRoutePoint(latitude: 48.0, longitude: 11.0, timestamp: base),
            DriveRoutePoint(latitude: 48.001, longitude: 11.0, timestamp: base.addingTimeInterval(5)),
        ]
        for (index, point) in points.enumerated() {
            try storage.appendRoutePoint(sessionID: sessionID, index: index, point: point, forceFlush: index == points.count - 1)
        }
        try storage.save(activeMetadata(sessionID: sessionID, routePointCount: 2, at: base.addingTimeInterval(5)))

        let reloaded = ActiveDriveFileStorage(baseDirectoryURL: root).load()
        #expect(reloaded.errorMessage == nil)
        #expect(reloaded.snapshot?.routeCoordinates == points)
    }

    @Test func accelerationTestSessionNeverCreatesADriveDraftOrFinishes() {
        var machine = DriveSessionMachine()
        #expect(machine.phase == .idle)
        #expect(machine.requestStart(.accelerationTest) == .proceed(.accelerationTest))

        machine.waitForAuthorization(.accelerationTest)
        #expect(machine.authorizationOrigin == .accelerationTest)
        #expect(!machine.hasDriveDraft)

        #expect(machine.begin(.accelerationTest) == .startedNew(.accelerationTest))
        #expect(machine.phase == .active(.accelerationTest))
        #expect(machine.isGPSStreaming)
        #expect(machine.isTestSessionActive)
        #expect(!machine.isDriveActive)
        #expect(!machine.hasDriveDraft)

        // A test run can never pause or be saved as a drive.
        #expect(!machine.pauseDrive())
        #expect(!machine.beginFinishingDrive())
        #expect(machine.phase == .active(.accelerationTest))

        // Starting something else while the test session runs is ignored.
        #expect(machine.requestStart(.accelerationTest) == .ignore)
        #expect(machine.requestStart(.drive) == .ignore)

        machine.reset()
        #expect(machine.phase == .idle)
        #expect(!machine.isGPSStreaming)
        #expect(!machine.hasDriveDraft)
    }

    @Test func driveSessionPausesResumesFinishesAndRetriesAfterFailure() {
        var machine = DriveSessionMachine()
        #expect(machine.requestStart(.drive) == .proceed(.drive))
        machine.waitForAuthorization(.drive)
        #expect(machine.authorizationOrigin == .drive)
        #expect(machine.begin(.drive) == .startedNew(.drive))
        #expect(machine.phase == .active(.drive))
        #expect(machine.isDriveActive)
        #expect(machine.hasDriveDraft)

        #expect(machine.pauseDrive())
        #expect(machine.phase == .paused)
        #expect(machine.hasDriveDraft)
        #expect(!machine.isGPSStreaming)
        #expect(machine.requestStart(.accelerationTest) == .ignore)
        #expect(machine.requestStart(.drive) == .proceed(.drive))

        #expect(machine.begin(.drive) == .resumedDrive)
        #expect(machine.isDriveActive)
        #expect(machine.beginFinishingDrive())
        #expect(machine.isFinishingDrive)
        #expect(machine.hasDriveDraft)
        #expect(!machine.beginFinishingDrive())
        #expect(machine.requestStart(.drive) == .ignore)

        // A failed save returns the draft to paused so the user can retry.
        machine.failFinishingDrive()
        #expect(machine.phase == .paused)
        #expect(machine.beginFinishingDrive())
        machine.reset()
        #expect(machine.phase == .idle)
    }

    @Test func deniedAuthorizationReturnsToIdleOrKeepsAPausedDriveDraft() {
        var idleMachine = DriveSessionMachine()
        idleMachine.waitForAuthorization(.drive)
        #expect(idleMachine.phase == .authorizing(.drive, resumingDrive: false))
        idleMachine.authorizationDenied()
        #expect(idleMachine.phase == .idle)

        var pausedMachine = DriveSessionMachine()
        #expect(pausedMachine.begin(.drive) == .startedNew(.drive))
        #expect(pausedMachine.pauseDrive())
        pausedMachine.waitForAuthorization(.drive)
        #expect(pausedMachine.phase == .authorizing(.drive, resumingDrive: true))
        #expect(pausedMachine.hasDriveDraft)
        pausedMachine.authorizationDenied()
        #expect(pausedMachine.phase == .paused)
        #expect(pausedMachine.hasDriveDraft)
        #expect(pausedMachine.begin(.accelerationTest) == nil)
        #expect(pausedMachine.begin(.drive) == .resumedDrive)

        var testMachine = DriveSessionMachine()
        testMachine.waitForAuthorization(.accelerationTest)
        testMachine.authorizationDenied()
        #expect(testMachine.phase == .idle)
        #expect(!testMachine.hasDriveDraft)
    }

    @Test func recoveryAndPermissionInterruptionRequireAnExplicitDriveDecision() {
        var machine = DriveSessionMachine()
        machine.restoreDriveForRecovery()
        #expect(machine.phase == .recovering)
        #expect(machine.isRecoveringDrive)
        #expect(machine.hasDriveDraft)
        #expect(machine.requestStart(.drive) == .chooseRecovery)
        #expect(machine.requestStart(.accelerationTest) == .chooseRecovery)

        machine.leaveRecoveryForResume()
        #expect(machine.phase == .paused)
        #expect(machine.requestStart(.drive) == .proceed(.drive))
        #expect(machine.begin(.drive) == .resumedDrive)

        machine.interruptActiveDrive()
        #expect(machine.phase == .recovering)
        #expect(machine.requestStart(.drive) == .chooseRecovery)

        machine.leaveRecoveryForResume()
        #expect(machine.beginFinishingDrive())
        #expect(machine.isFinishingDrive)
        #expect(machine.hasDriveDraft)
        #expect(machine.requestStart(.accelerationTest) == .ignore)
    }

    @Test func accelerationTimingInterpolatesLaunchAndTargetCrossings() {
        var timing = AccelerationTimingMachine()
        let start: TimeInterval = 10_000
        timing.arm(
            targetKmh: 100,
            referenceSample: AccelerationSample(timestamp: start, speedKmh: 0)
        )
        #expect(timing.state == .waitingForMovement)
        #expect(timing.canBeginAccelerationRun)

        let launch = timing.process(
            AccelerationSample(timestamp: start + 1, speedKmh: 10, speedAccuracyMetersPerSecond: 0.6)
        )
        guard case .started(let startedAt) = launch else {
            Issue.record("Expected launch to start timing, got \(launch)")
            return
        }
        #expect(abs(startedAt - (start + 0.2)) < 0.000_001)
        #expect(timing.state == .timing)

        let finish = timing.process(
            AccelerationSample(timestamp: start + 3, speedKmh: 110, speedAccuracyMetersPerSecond: 0.6)
        )
        guard case .completed(let reportedStart, let endedAt, let duration) = finish else {
            Issue.record("Expected target to complete the run, got \(finish)")
            return
        }
        #expect(abs(reportedStart - (start + 0.2)) < 0.000_001)
        #expect(abs(endedAt - (start + 2.8)) < 0.000_001)
        #expect(abs(duration - 2.6) < 0.000_001)
        #expect(timing.state == .completed)
        #expect(!timing.canBeginAccelerationRun)
        #expect(timing.runStartedAt == nil)

        let extra = timing.process(AccelerationSample(timestamp: start + 4, speedKmh: 150))
        #expect(extra == .none)
        #expect(timing.state == .completed)
    }

    @Test func accelerationTimingRequiresAStandstillBeforeLaunching() {
        var timing = AccelerationTimingMachine()
        let start: TimeInterval = 20_000
        timing.arm(
            targetKmh: 100,
            referenceSample: AccelerationSample(timestamp: start, speedKmh: 40)
        )
        #expect(!timing.canBeginAccelerationRun)

        let moving = timing.process(AccelerationSample(timestamp: start + 1, speedKmh: 80))
        #expect(moving == .none)
        #expect(timing.state == .waitingForMovement)
        #expect(!timing.canBeginAccelerationRun)

        let stopped = timing.process(AccelerationSample(timestamp: start + 2, speedKmh: 0))
        #expect(stopped == .none)
        #expect(timing.canBeginAccelerationRun)

        let launch = timing.process(AccelerationSample(timestamp: start + 3, speedKmh: 50))
        guard case .started(let startedAt) = launch else {
            Issue.record("Expected standstill to re-arm the launch, got \(launch)")
            return
        }
        #expect(abs(startedAt - (start + 2.04)) < 0.000_001)
        #expect(timing.state == .timing)
    }

    @Test func accelerationTimingInterruptsWhenSamplesAreMissingOrImplausible() {
        var timing = AccelerationTimingMachine()
        let start: TimeInterval = 30_000
        timing.arm(
            targetKmh: 100,
            referenceSample: AccelerationSample(timestamp: start, speedKmh: 0)
        )
        _ = timing.process(AccelerationSample(timestamp: start + 1, speedKmh: 10))
        #expect(timing.state == .timing)

        let gapped = timing.process(AccelerationSample(timestamp: start + 4, speedKmh: 110))
        #expect(gapped == .interrupted)
        #expect(timing.state == .ready)
        #expect(!timing.canBeginAccelerationRun)
        #expect(timing.runStartedAt == nil)

        timing.arm(
            targetKmh: 100,
            referenceSample: AccelerationSample(timestamp: start + 5, speedKmh: 0)
        )
        let implausible = timing.process(AccelerationSample(timestamp: start + 6, speedKmh: -5))
        #expect(implausible == .interrupted)
        #expect(timing.state == .ready)
    }

    @Test func accelerationTimingRejectsInaccurateSpeedSamples() {
        var timing = AccelerationTimingMachine()
        let start: TimeInterval = 35_000

        // A poor reference fix cannot arm the standstill detector.
        timing.arm(
            targetKmh: 100,
            referenceSample: AccelerationSample(
                timestamp: start,
                speedKmh: 0,
                speedAccuracyMetersPerSecond: 3
            )
        )
        #expect(timing.state == .waitingForMovement)
        #expect(!timing.canBeginAccelerationRun)

        timing.arm(
            targetKmh: 100,
            referenceSample: AccelerationSample(
                timestamp: start + 1,
                speedKmh: 0,
                speedAccuracyMetersPerSecond: 0.5
            )
        )
        #expect(timing.canBeginAccelerationRun)

        let noisy = timing.process(
            AccelerationSample(
                timestamp: start + 2,
                speedKmh: 10,
                speedAccuracyMetersPerSecond: 2.1
            )
        )
        #expect(noisy == .interrupted)
        #expect(timing.state == .ready)

        // At the threshold itself a sample is still accepted.
        timing.arm(
            targetKmh: 100,
            referenceSample: AccelerationSample(
                timestamp: start + 3,
                speedKmh: 0,
                speedAccuracyMetersPerSecond: 2.0
            )
        )
        #expect(timing.canBeginAccelerationRun)
    }

    @Test func accelerationTimingMatchesOneAndTenHertzCadences() {
        func run(step: TimeInterval, sampleCount: Int) -> AccelerationTimingOutcome? {
            var timing = AccelerationTimingMachine()
            timing.arm(
                targetKmh: 100,
                referenceSample: AccelerationSample(timestamp: 0, speedKmh: 0, speedAccuracyMetersPerSecond: 0.5)
            )
            for index in 1...sampleCount {
                let time = Double(index) * step
                let outcome = timing.process(
                    AccelerationSample(
                        timestamp: time,
                        speedKmh: 10 * time,
                        speedAccuracyMetersPerSecond: 0.5
                    )
                )
                if case .completed = outcome { return outcome }
            }
            return nil
        }

        guard case .completed(let slowStart, let slowEnd, let slowDuration) = run(step: 1, sampleCount: 12),
              case .completed(let fastStart, let fastEnd, let fastDuration) = run(step: 0.1, sampleCount: 120) else {
            Issue.record("Expected both sample cadences to complete the run")
            return
        }
        #expect(abs(slowStart - 0.2) < 0.000_001)
        #expect(abs(fastStart - 0.2) < 0.000_001)
        #expect(abs(slowEnd - 10) < 0.000_001)
        #expect(abs(fastEnd - 10) < 0.000_001)
        #expect(abs(slowDuration - 9.8) < 0.000_001)
        #expect(abs(fastDuration - 9.8) < 0.000_001)
    }

    @Test func accelerationTimingHandlesLaunchAndTargetWithinOneSampleInterval() {
        var timing = AccelerationTimingMachine()
        let start: TimeInterval = 40_000
        timing.arm(
            targetKmh: 100,
            referenceSample: AccelerationSample(timestamp: start, speedKmh: 0)
        )

        let finish = timing.process(AccelerationSample(timestamp: start + 1, speedKmh: 120))
        guard case .completed(let startedAt, let endedAt, let duration) = finish else {
            Issue.record("Expected a single-sample launch and finish, got \(finish)")
            return
        }
        #expect(abs((startedAt - start) - (2.0 / 120.0)) < 0.000_001)
        #expect(abs((endedAt - start) - (100.0 / 120.0)) < 0.000_001)
        #expect(abs(duration - (98.0 / 120.0)) < 0.000_001)
        #expect(timing.state == .completed)

        timing.reset()
        #expect(timing.state == .ready)
        #expect(timing.runStartedAt == nil)
        #expect(!timing.canBeginAccelerationRun)
    }

    @Test func accelerationSampleClockMapsWallClockJumpsToMonotonicTime() {
        let batch = [
            Date(timeIntervalSince1970: 1_000),
            Date(timeIntervalSince1970: 1_001)
        ]
        let first = AccelerationTimingClock.sampleTimes(
            locationTimestamps: batch,
            callbackMonotonic: 50
        )
        #expect(first == [49, 50])

        // A large forward wall-clock jump between callbacks must not leak into
        // the monotonic clock; only the elapsed uptime and in-batch spacing count.
        let jumped = AccelerationTimingClock.sampleTimes(
            locationTimestamps: [
                Date(timeIntervalSince1970: 9_000),
                Date(timeIntervalSince1970: 9_001)
            ],
            callbackMonotonic: 51
        )
        #expect(jumped == [50, 51])
        #expect(AccelerationTimingClock.sampleTimes(locationTimestamps: [], callbackMonotonic: 0).isEmpty)
    }

    @Test func requestGenerationRejectsStaleAsyncResults() {
        var generation = RequestGeneration()
        #expect(generation.value == 0)
        #expect(generation.isCurrent(0))

        let first = generation.advance()
        #expect(first == 1)
        #expect(generation.isCurrent(first))
        #expect(!generation.isCurrent(0))

        // Advancing for a newer search, directions request or media refresh
        // invalidates everything that started before it.
        let second = generation.advance()
        #expect(second == 2)
        #expect(!generation.isCurrent(first))
        #expect(generation.isCurrent(second))

        var search = RequestGeneration()
        let started = search.value
        #expect(search.isCurrent(started))
        search.advance()
        #expect(!search.isCurrent(started))
    }

    private func temporaryHistoryStorage() -> (URL, UserDefaults, String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("VeluraLogic-\(UUID().uuidString)")
        let suiteName = "VeluraLogicTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (root, defaults, suiteName)
    }

    private func activeMetadata(sessionID: UUID, routePointCount: Int, at date: Date) -> ActiveDriveMetadata {
        ActiveDriveMetadata(
            sessionID: sessionID,
            startedAt: date.addingTimeInterval(-60),
            elapsedSeconds: 60,
            distanceKm: 1.2,
            topSpeedKmh: 55,
            routePointCount: routePointCount,
            updatedAt: date,
            lastLocationAt: date,
            routeSegmentIndex: 0,
            interruptionGaps: [],
            pendingGapStartAt: nil
        )
    }
}

private final class GPXXMLValidator: NSObject, XMLParserDelegate {
    private(set) var trackSegmentCount = 0
    private(set) var trackPointCount = 0

    func parse(xml: String) -> Bool {
        trackSegmentCount = 0
        trackPointCount = 0
        let parser = XMLParser(data: Data(xml.utf8))
        parser.delegate = self
        return parser.parse()
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        if elementName == "trkseg" {
            trackSegmentCount += 1
        } else if elementName == "trkpt" {
            trackPointCount += 1
        }
    }
}

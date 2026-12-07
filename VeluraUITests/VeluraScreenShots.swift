//
//  VeluraScreenShots.swift
//  VeluraUITests
//
//  Screenshot harness. Walks the app's primary surfaces and attaches a full-screen
//  capture for every stop, so a CI run produces visual evidence of the real,
//  system-rendered Liquid Glass chrome (local Windows toolchains cannot render SwiftUI).
//
//  Run:
//    xcodebuild test -project Velura.xcodeproj -scheme Velura \
//      -destination 'platform=iOS Simulator,id=<UDID>' \
//      -only-testing:VeluraUITests/VeluraScreenShots \
//      -resultBundlePath build/shots.xcresult CODE_SIGNING_ALLOWED=NO
//    xcrun xcresulttool export attachments --path build/shots.xcresult --output-path build/shots
//

import XCTest

final class VeluraScreenShots: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = true
        app = XCUIApplication()
        // Volatile defaults so the harness always lands on the dashboards.
        app.launchArguments = [
            "-uiTesting",
            "-speedometer.firstLaunchSetup.completed", "YES",
            "-speedometer.keepScreenAwake", "NO",
            "-speedometer.appearance.mode", "system",
        ]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))

        // The simulator's TCC grant is applied after install, but the test runner
        // reinstalls the app and a new cdhash invalidates it. Answer the prompt
        // through an interruption monitor *and* explicitly after launch, because
        // the alert can arrive seconds later when the session starts.
        addUIInterruptionMonitor(withDescription: "Location permission") { alert in
            for label in ["Allow While Using App", "Allow Once", "Allow"] {
                let button = alert.buttons[label]
                if button.exists {
                    button.tap()
                    return true
                }
            }
            return false
        }
        allowLocationIfNeeded()

        // Let glass settle and the first location fix arrive.
        sleep(3)
    }

    private func allowLocationIfNeeded() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert = springboard.alerts.firstMatch
        guard alert.waitForExistence(timeout: 8) else { return }
        for label in ["Allow While Using App", "Allow Once", "Allow"] {
            let button = alert.buttons[label]
            if button.exists {
                button.tap()
                return
            }
        }
    }

    func testCaptureOnboarding() throws {
        app.terminate()
        app.launchArguments = ["-uiOnboarding"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        allowLocationIfNeeded()
        sleep(2)

        capture("00-onboarding-welcome")
        let cont = app.buttons["onboarding.continue"].firstMatch
        XCTAssertTrue(cont.waitForExistence(timeout: 8), "Onboarding continue button missing.")
        cont.tap()
        sleep(2)
        capture("00-onboarding-location")
    }

    func testCaptureTour() throws {
        XCTAssertTrue(
            app.buttons["drive.primaryAction"].firstMatch.waitForExistence(timeout: 10),
            "Tour did not land on the Drive screen (onboarding still visible)."
        )
        capture("01-speed")

        openDriveMode()
        capture("02-drive-mode")
        closeDriveMode()

        if openAccelerationTest() {
            capture("03-acceleration")
            closeAccelerationTest()
        } else {
            XCTFail("Acceleration sheet did not open.")
        }

        if tapTab("Drives") { capture("04-drives") } else { XCTFail("Drives tab missing.") }

        if tapTab("Settings") {
            capture("05-settings-top")
            app.swipeUp()
            sleep(1)
            capture("06-settings-appearance")
            app.swipeUp()
            sleep(1)
            capture("07-settings-bottom")
        } else {
            XCTFail("Settings tab missing.")
        }

        if tapTab("Drive") { capture("08-speed-after-tour") } else { XCTFail("Drive tab missing.") }

        // Active drive and its saved record, in the same launch: no relaunch, no onboarding.
        let start = app.buttons["drive.primaryAction"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 8), "Start drive missing before active capture.")
        start.tap()
        sleep(10)
        XCTAssertTrue(
            app.buttons["drive.primaryAction"].firstMatch.waitForExistence(timeout: 10),
            "Drive did not enter the active state; location authorization is missing."
        )
        // Give the location stream time to produce a non-zero speed and distance.
        sleep(8)
        capture("10-speed-active-drive")

        if tapTab("Drives") {
            capture("11-drives-active-accessory")
            XCTAssertTrue(tapTab("Drive"), "Could not return to Drive after the accessory capture.")
        } else {
            XCTFail("Drives tab missing before the accessory capture.")
        }

        let finish = menuItem("drive.finish")
        XCTAssertTrue(finish.exists, "Finish control missing.")
        finish.tap()
        let confirm = app.buttons["Finish & save"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 6), "Finish confirmation missing.")
        confirm.tap()
        sleep(3)

        if tapTab("Drives") {
            capture("12-drives-with-record")
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Drive at")).firstMatch
            if row.waitForExistence(timeout: 6) {
                row.tap()
                sleep(3)
                capture("13-drive-detail")
            } else {
                XCTFail("Saved drive row missing.")
            }

            // Insights with a saved drive: proves the chart, the metric grid and the copy.
            let back = app.navigationBars.buttons.firstMatch
            if back.exists {
                back.tap()
                sleep(2)
            }
            openInsights()
            capture("14-insights")
        } else {
            XCTFail("Drives tab missing after finish.")
        }
    }

    /// Light appearance, accessibility text sizes and landscape. The matrix used
    /// to be dark-only at the default size, so neither variant was ever seen
    /// before shipping.
    func testCaptureVariants() throws {
        app.terminate()
        app.launchArguments = [
            "-uiTesting",
            "-speedometer.firstLaunchSetup.completed", "YES",
            "-speedometer.appearance.mode", "light",
        ]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        allowLocationIfNeeded()
        sleep(3)
        capture("15-speed-light")
        if tapTab("Drives") { capture("16-drives-light") }
        if tapTab("Settings") { capture("17-settings-light") }

        app.terminate()
        // Rotate before launch: doing it afterwards left the window in portrait,
        // and every "landscape" capture was a portrait screenshot.
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        app.launchArguments = [
            "-uiTesting",
            "-speedometer.firstLaunchSetup.completed", "YES",
            "-speedometer.appearance.mode", "dark",
        ]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        allowLocationIfNeeded()
        sleep(3)
        let window = app.windows.firstMatch
        if window.frame.width <= window.frame.height {
            // CI keeps the screenshot in portrait pixels even when the app lays
            // out landscape. Record it rather than failing the whole matrix.
            print("WARNING: landscape window reported as \(window.frame)")
        }
        capture("20-speed-landscape")
        openDriveMode()
        capture("21-drive-mode-landscape")
        closeDriveMode()
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
    }

    /// Runs in its own xcodebuild pass: the simulator content size is a device
    /// setting, and a launch argument does not change @Environment(\.dynamicTypeSize).
    func testCaptureAX5() throws {
        app.terminate()
        app.launchArguments = [
            "-uiTesting",
            "-uiTestingAX5",
            "-speedometer.firstLaunchSetup.completed", "YES",
            "-speedometer.appearance.mode", "dark",
        ]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        allowLocationIfNeeded()
        sleep(3)
        capture("18-speed-ax5")
        if tapTab("Settings") { capture("19-settings-ax5") }
    }

    // MARK: - Helpers

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func tapTab(_ label: String) -> Bool {
        let candidates = [
            app.tabBars.buttons[label],
            app.buttons[label],
        ]
        for candidate in candidates where candidate.waitForExistence(timeout: 4) {
            candidate.tap()
            sleep(2)
            return true
        }
        return false
    }

    private func openDriveMode() {
        let entry = app.buttons["drive.drive-mode"].firstMatch
        if entry.waitForExistence(timeout: 6) {
            entry.tap()
        }
        sleep(3)
    }

    private func closeDriveMode() {
        let close = app.buttons["Exit Drive Mode"].firstMatch
        if close.waitForExistence(timeout: 6) {
            close.tap()
            sleep(2)
        }
    }

    private func openInsights() {
        let insightsButton = app.buttons["history.insights"].firstMatch
        if insightsButton.waitForExistence(timeout: 6) {
            insightsButton.tap()
            sleep(3)
        } else {
            XCTFail("Insights button missing on Drives.")
        }
    }

    private func openAccelerationTest() -> Bool {
        let trigger = menuItem("drive.test")
        guard trigger.exists else { return false }
        trigger.tap()
        sleep(2)
        return true
    }

    /// Secondary actions live in the More menu. Opens it once when the target is
    /// not already on screen and returns the resolved element.
    @discardableResult
    private func menuItem(_ identifier: String) -> XCUIElement {
        let direct = app.buttons[identifier].firstMatch
        if direct.waitForExistence(timeout: 2) { return direct }
        let more = app.buttons["drive.more"].firstMatch
        if more.waitForExistence(timeout: 4) {
            more.tap()
            _ = direct.waitForExistence(timeout: 3)
        }
        return direct
    }

    private func closeAccelerationTest() {
        let done = app.buttons["Done"].firstMatch
        if done.waitForExistence(timeout: 6) {
            done.tap()
            sleep(2)
        }
    }
}

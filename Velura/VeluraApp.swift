//
//  VeluraApp.swift
//  Velura
//

import SwiftUI

@main
struct VeluraApp: App {
    init() {
        // The screenshot runner can relaunch the app without launch arguments after a test.
        // Persist the setup flag once so every capture lands on the product, not onboarding.
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-uiTesting") {
            UserDefaults.standard.set(true, forKey: "speedometer.firstLaunchSetup.completed")
        }
        if arguments.contains("-uiOnboarding") {
            UserDefaults.standard.set(false, forKey: "speedometer.firstLaunchSetup.completed")
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .modifier(ScreenshotTypeSizeOverride())
        }
    }
}

/// The simulator does not deliver `simctl ui content_size` or
/// `-UIPreferredContentSizeCategoryName` to a launched app on CI, so the
/// screenshot harness needs an in-app switch to prove the AX5 layout.
private struct ScreenshotTypeSizeOverride: ViewModifier {
    private var isAX5: Bool {
        ProcessInfo.processInfo.arguments.contains("-uiTestingAX5")
    }

    func body(content: Content) -> some View {
        if isAX5 {
            content.dynamicTypeSize(.accessibility5)
        } else {
            content
        }
    }
}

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
        }
    }
}

import AppKit
import HoursApp
import SwiftUI

@main
@MainActor
struct WorkHoursApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var environment: AppEnvironment

    init() {
        LaunchPolicy.disableDatalessReads()
        _environment = State(initialValue: AppEnvironment())
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(environment: environment)
        } label: {
            MenuBarLabel(environment: environment)
        }
        .menuBarExtraStyle(.window)

        Window("Setup", id: "setup") {
            SetupView(environment: environment)
        }
        .windowResizability(.contentSize)

        Window("Review", id: "review") {
            ReviewView(environment: environment)
        }

        Window("Settings", id: "settings") {
            SettingsView(environment: environment)
        }

        Window("Work Hours Error", id: "store-error") {
            StoreErrorView(environment: environment)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

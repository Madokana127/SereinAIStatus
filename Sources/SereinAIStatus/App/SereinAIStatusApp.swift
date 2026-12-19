//
//  SereinAIStatusApp.swift
//  SereinAIStatus
//
//  Stage 3: AppKit menu bar (accessory) entry point wiring AppState to the
//  MenuBarController.
//

import AppKit
import Foundation

@main
struct SereinAIStatusApp {
    @MainActor private static var retainedDelegate: AppDelegate?

    @MainActor
    static func main() {
        let application = NSApplication.shared
        // Menu bar accessory app: no Dock icon, no main window.
        application.setActivationPolicy(.accessory)

        let delegate = AppDelegate()
        retainedDelegate = delegate
        application.delegate = delegate
        application.run()
    }
}

// MARK: - AppDelegate

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var appState: AppState?
    private var menuBarController: MenuBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let state = AppState()
        appState = state

        let menuBar = MenuBarController(appState: state)
        menuBarController = menuBar

        state.startMonitoring()
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState?.stopMonitoring()
        menuBarController?.invalidate()
        menuBarController = nil
        appState = nil
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }
}

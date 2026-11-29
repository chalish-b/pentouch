import SwiftUI

@main
struct TabletBridgeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuView(bridge: delegate.bridge)
        } label: {
            Image(systemName: icon)
        }
        .menuBarExtraStyle(.window)
    }

    private var icon: String {
        switch delegate.bridge.status {
        case .off: "pencil.slash"
        case .connected: "pencil.tip.crop.circle.fill"
        default: "pencil.tip.crop.circle"
        }
    }
}

/// Opening the app turns the bridge on; quitting turns it off before the app exits, so the tablet
/// is left with nothing running.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let bridge = Bridge()

    func applicationDidFinishLaunching(_ notification: Notification) {
        bridge.checkAccessibility()
        bridge.turnOn()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard bridge.isOn else { return .terminateNow }
        Task {
            await bridge.turnOff()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

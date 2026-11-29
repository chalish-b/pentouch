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

        Window("Tablet Bridge Settings", id: SettingsView.windowID) {
            SettingsView(bridge: delegate.bridge)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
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
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A plain `kill` turns everything off before exiting, like Quit does. Not through
        // `NSApp.terminate`: from inside this main-queue handler, it would wait for a teardown that
        // can't run until the handler returns.
        signalSources = [SIGTERM, SIGINT].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [bridge] in
                bridge.quitting = true
                Task {
                    await bridge.turnOff()
                    exit(0)
                }
            }
            source.resume()
            return source
        }
        bridge.checkAccessibility()
        bridge.turnOn()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        bridge.quitting = true
        guard bridge.status != .off else { return .terminateNow }
        Task {
            await bridge.turnOff()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

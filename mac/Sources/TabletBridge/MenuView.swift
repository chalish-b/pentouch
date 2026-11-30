import SwiftUI

struct MenuView: View {
    @Bindable var bridge: Bridge
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tablet Bridge").font(.headline)
                    Text(statusText).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Tablet Bridge", isOn: $bridge.isOn)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }

            ForEach([bridge.problem, bridge.clientsProblem].compactMap(\.self), id: \.self) { problem in
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !bridge.accessibilityTrusted {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Allow Tablet Bridge under Accessibility so the pen and gestures can control the Mac.")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Accessibility Settings") { bridge.openAccessibilitySettings() }
                }
            }

            if bridge.offersDeviceChoice {
                Picker("Device", selection: $bridge.deviceChoice) {
                    if bridge.deviceChoice.isEmpty {
                        Text("Choose a device").tag("")
                    }
                    ForEach(bridge.devices) { device in
                        Text(device.authorized ? device.name : "\(device.name) (not allowed yet)").tag(device.id)
                    }
                    if !bridge.deviceChoice.isEmpty && !bridge.devices.contains(where: { $0.id == bridge.deviceChoice }) {
                        Text("\(bridge.deviceChoiceName) (not plugged in)").tag(bridge.deviceChoice)
                    }
                }
                .disabled(bridge.status == .stopping)
            }

            if bridge.displays.count > 1 {
                Divider()
                Picker("Display", selection: $bridge.displayChoice) {
                    Text("Main display").tag("")
                    ForEach(bridge.displays) { Text($0.name).tag($0.id) }
                }
            }

            Divider()
            ProfilePicker(bridge: bridge)

            if case .connected = bridge.status {
                Divider()
                if bridge.adjustingArea {
                    Text("Drag the area on the tablet with one finger, pinch to resize it.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Done Adjusting") { bridge.finishAdjustingArea() }
                } else {
                    Button("Adjust Drawing Area…") { bridge.adjustArea() }
                }
            }

            Divider()

            HStack {
                Button("Settings…") {
                    openWindow(id: SettingsView.windowID)
                    NSApp.activate()
                }
                .keyboardShortcut(",")
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    private var statusText: String {
        switch bridge.status {
        case .off: "Off"
        case .waitingForTablet:
            bridge.deviceChoice.isEmpty ? "Waiting for the tablet…" : "Waiting for \(bridge.deviceChoiceName)…"
        case .chooseDevice: "Several devices are plugged in"
        case .unauthorized: "Allow USB debugging on the tablet"
        case .installing: "Installing the tablet app…"
        case .starting: "Opening the tablet app…"
        case .connected(let name): "Connected to \(name)"
        case .stopping: "Turning off…"
        }
    }
}

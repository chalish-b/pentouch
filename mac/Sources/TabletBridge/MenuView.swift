import SwiftUI

struct MenuView: View {
    @Bindable var bridge: Bridge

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

            if let problem = bridge.problem {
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

            Divider()

            if bridge.displays.count > 1 {
                Picker("Display", selection: $bridge.displayChoice) {
                    Text("Main display").tag("")
                    ForEach(bridge.displays) { Text($0.name).tag($0.id) }
                }
            }

            Grid(alignment: .leading, verticalSpacing: 6) {
                speed("Pan", $bridge.panSpeed)
                speed("Zoom", $bridge.zoomSpeed)
                speed("Rotate", $bridge.rotateSpeed)
            }

            Divider()

            HStack {
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    private func speed(_ label: String, _ value: Binding<Double>) -> some View {
        GridRow {
            Text(label)
            Slider(value: value, in: 0.25...3)
            Text(String(format: "%.1f×", value.wrappedValue))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
        }
    }

    private var statusText: String {
        switch bridge.status {
        case .off: "Off"
        case .waitingForTablet: "Waiting for the tablet…"
        case .unauthorized: "Allow USB debugging on the tablet"
        case .installing: "Installing the tablet app…"
        case .starting: "Opening the tablet app…"
        case .connected(let name): "Connected to \(name)"
        case .stopping: "Turning off…"
        }
    }
}

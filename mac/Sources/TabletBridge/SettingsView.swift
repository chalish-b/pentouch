import AppKit
import SwiftUI
import TabletCore

/// The profiles, and what the selected one's taps, pen and tablet buttons do. Changes apply
/// straight away.
struct SettingsView: View {
    static let windowID = "settings"
    @Bindable var bridge: Bridge
    /// The shortcut field listening for a shortcut, if any: one at a time.
    @State private var recording: String?
    /// The profile the delete button was clicked for, while asking.
    @State private var deleting: Profile?

    private static let fingerNames = [2: "Two fingers", 3: "Three fingers", 4: "Four fingers"]

    var body: some View {
        Form {
            Section {
                LabeledContent("Profile") {
                    HStack {
                        ProfilePicker(bridge: bridge)
                            .labelsHidden()
                        Button { bridge.addProfile() } label: { Image(systemName: "plus") }
                            .help("New profile, a copy of this one")
                            .disabled(!bridge.canChangeProfile)
                        Button { deleting = bridge.profiles.selected } label: { Image(systemName: "trash") }
                            .help("Delete this profile")
                            .disabled(!bridge.canChangeProfile || bridge.profiles.all.count == 1)
                    }
                    .buttonStyle(.borderless)
                }
                TextField("Name", text: $bridge.profileName, prompt: Text("Untitled"))
            }
            .confirmationDialog("Delete the profile “\(deleting?.title ?? "")”?",
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                presenting: deleting) { profile in
                Button("Delete", role: .destructive) { bridge.deleteProfile(profile.id) }
            } message: { _ in
                Text("Its taps, pen settings, tablet buttons and drawing area go with it.")
            }

            Section("Finger taps") {
                ForEach(Array(GestureConfig.tapFingers), id: \.self) { n in
                    LabeledContent(Self.fingerNames[n] ?? "\(n) fingers") { field("tap\(n)", $bridge.settings.taps[n]) }
                }
            }

            Section("Pen") {
                LabeledContent("Side button") {
                    HStack {
                        field("pen", $bridge.settings.penButton.action)
                        holdToggle($bridge.settings.penButton.hold, for: bridge.settings.penButton)
                    }
                }
                Toggle(isOn: $bridge.settings.tipClicks) {
                    Text("Click with the tip")
                    Text("Touch the tablet to click. Turn off to move the pointer without clicking.")
                }
            }

            Section("Tablet buttons") {
                ForEach($bridge.settings.buttons) { $button in
                    buttonRow($button)
                }
                Button("Add Button") { bridge.settings.buttons.append(PadButton()) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .frame(minHeight: 360, idealHeight: 620)
    }

    private func buttonRow(_ button: Binding<PadButton>) -> some View {
        let id = button.wrappedValue.id
        let buttons = bridge.settings.buttons
        let index = buttons.firstIndex { $0.id == id } ?? 0
        return HStack {
            TextField("Label", text: button.label, prompt: Text(button.wrappedValue.action?.description ?? "Label"))
                .labelsHidden()
            field(id.uuidString, button.action)
            holdToggle(button.binding.hold, for: button.wrappedValue.binding)
            Button { move(id, by: -1) } label: { Image(systemName: "chevron.up") }
                .disabled(index == 0)
                .help("Move towards the corner")
            Button { move(id, by: 1) } label: { Image(systemName: "chevron.down") }
                .disabled(index == buttons.count - 1)
                .help("Move away from the corner")
            Button { bridge.settings.buttons.removeAll { $0.id == id } } label: { Image(systemName: "trash") }
                .help("Remove")
        }
        .buttonStyle(.borderless)
    }

    private func field(_ id: String, _ action: Binding<PadAction?>) -> ActionField {
        ActionField(action: action, recording: Binding(
            get: { recording == id },
            set: { recording = $0 ? id : (recording == id ? nil : recording) }))
    }

    /// Whether a button holds its binding down like a key, or presses it once.
    private func holdToggle(_ hold: Binding<Bool>, for binding: PadBinding?) -> some View {
        Toggle("Hold", isOn: hold)
            .toggleStyle(.checkbox)
            .disabled(binding == nil)
            .help("Held down for as long as the button is, like a key. Off, it's pressed once as the button goes down.")
    }

    private func move(_ id: UUID, by offset: Int) {
        var buttons = bridge.settings.buttons
        guard let from = buttons.firstIndex(where: { $0.id == id }), buttons.indices.contains(from + offset) else { return }
        buttons.swapAt(from, from + offset)
        bridge.settings.buttons = buttons
    }
}

/// Switches between the profiles, when they can be switched.
struct ProfilePicker: View {
    @Bindable var bridge: Bridge

    var body: some View {
        Picker("Profile", selection: $bridge.profileID) {
            ForEach(bridge.profiles.all) { Text($0.title).tag($0.id) }
        }
        .disabled(!bridge.canChangeProfile)
    }
}

/// Click it, then type a shortcut to record it, or press and let go of modifiers alone; a click
/// anywhere stops recording without changing it, so any key can be recorded, Escape included. Its
/// menu has the mouse clicks, and None.
struct ActionField: View {
    @Binding var action: PadAction?
    @Binding var recording: Bool
    @State private var monitors: [Any] = []

    var body: some View {
        HStack(spacing: 4) {
            // A click on it while recording stops at the mouse-down and starts again here, so it
            // keeps recording.
            Button(action: { recording = true }) {
                Text(recording ? "Type a shortcut" : action?.description ?? "None")
                    .foregroundStyle(action == nil && !recording ? .secondary : .primary)
                    .frame(minWidth: 100)
            }
            .buttonStyle(.bordered)
            Menu {
                Button("Left Click") { action = .click(.left) }
                Button("Middle Click") { action = .click(.middle) }
                Button("Right Click") { action = .click(.right) }
                Divider()
                Button("None") { action = nil }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Mouse clicks, or none")
        }
        // Listens only while this field is the one recording.
        .onChange(of: recording, initial: true) { listen(recording) }
        .onDisappear { recording = false; listen(false) }
    }

    private func listen(_ on: Bool) {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        guard on else { return }
        // Clicking elsewhere, say into a label, means typing there, not recording.
        let click = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            MainActor.assumeIsolated { recording = false }
            return event
        }
        let key = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard !event.isARepeat else { return nil }
            let modifiers = Self.modifiers(event.modifierFlags), keyCode = event.keyCode, key = Self.name(of: event)
            MainActor.assumeIsolated {
                action = .shortcut(Shortcut(keyCode: keyCode, modifiers: modifiers, key: key))
                recording = false
            }
            // Recorded, not typed.
            return nil
        }
        // Modifiers pressed and all let go with no key in between are recorded on their own.
        let pressed = PressedModifiers()
        let modifier = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            let now = Self.modifiers(event.modifierFlags), keyCode = event.keyCode
            MainActor.assumeIsolated {
                if !now.isEmpty {
                    pressed.modifiers.formUnion(now)
                    // Not Caps Lock or Fn, which change the flags too.
                    if Shortcut.modifierKeyCodes.contains(keyCode) { pressed.keyCode = keyCode }
                } else if !pressed.modifiers.isEmpty {
                    action = .shortcut(Shortcut(keyCode: pressed.keyCode, modifiers: pressed.modifiers, key: ""))
                    recording = false
                }
            }
            return event
        }
        monitors = [click, key, modifier].compactMap(\.self)
    }

    private final class PressedModifiers {
        var modifiers: Shortcut.Modifiers = []
        /// The last of them pressed.
        var keyCode: UInt16 = 0
    }

    nonisolated private static func modifiers(_ flags: NSEvent.ModifierFlags) -> Shortcut.Modifiers {
        var modifiers: Shortcut.Modifiers = []
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        return modifiers
    }

    /// The key as the current keyboard layout types it, or its name for keys that type nothing visible.
    nonisolated private static func name(of event: NSEvent) -> String {
        if let name = keyNames[event.keyCode] { return name }
        let typed = (event.characters(byApplyingModifiers: []) ?? "").uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? "Key \(event.keyCode)" : typed
    }

    nonisolated private static let keyNames: [UInt16: String] = [
        0x31: "Space", 0x24: "Return", 0x4C: "Enter", 0x30: "Tab", 0x33: "Delete", 0x75: "Fwd Delete", 0x35: "Esc",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑", 0x73: "Home", 0x77: "End", 0x74: "Page Up", 0x79: "Page Down",
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6", 0x62: "F7", 0x64: "F8",
        0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12",
    ]
}

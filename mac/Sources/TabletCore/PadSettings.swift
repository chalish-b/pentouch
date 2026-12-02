import Foundation

/// A keyboard shortcut, as a physical key and the modifiers held with it. Physical keys keep it
/// working whatever the keyboard layout.
public struct Shortcut: Codable, Hashable, Sendable, CustomStringConvertible {
    public struct Modifiers: OptionSet, Codable, Hashable, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        public static let control = Modifiers(rawValue: 1)
        public static let option = Modifiers(rawValue: 2)
        public static let shift = Modifiers(rawValue: 4)
        public static let command = Modifiers(rawValue: 8)
    }

    /// A macOS virtual key code.
    public var keyCode: UInt16
    public var modifiers: Modifiers
    /// The key's name as it was typed when the shortcut was recorded, e.g. "Z" or "Space".
    public var key: String

    public init(keyCode: UInt16, modifiers: Modifiers, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    /// Left and right Command, Shift, Option and Control.
    public static let modifierKeyCodes: Set<UInt16> = [0x37, 0x36, 0x38, 0x3C, 0x3A, 0x3D, 0x3B, 0x3E]

    /// Modifiers alone, held like any other key: `keyCode` is one of them, and `key` is empty.
    public var isModifierOnly: Bool { Self.modifierKeyCodes.contains(keyCode) }

    /// The way macOS menus write it: ⌃⌥⇧⌘ then the key.
    public var description: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + key
    }

    public static let undo = Shortcut(keyCode: 0x06, modifiers: [.command], key: "Z")
    public static let redo = Shortcut(keyCode: 0x06, modifiers: [.command, .shift], key: "Z")
}

/// What a tap, a tablet button or the pen's side button presses: a shortcut, or a mouse button
/// where the pen is (or the cursor, with the pen away). Each works like a key: pressed and let go
/// of at once, or held down for as long as its button is (`PadBinding`).
public enum PadAction: Hashable, Sendable, CustomStringConvertible {
    case shortcut(Shortcut)
    case click(MouseButton)

    public enum MouseButton: String, Codable, Hashable, Sendable {
        case left, right, middle
    }

    /// Whether a button bound to it holds it unless the user chooses otherwise: mouse buttons and
    /// modifiers alone, which are for holding, but not shortcuts, which are mostly for doing once.
    public var holdsByDefault: Bool {
        switch self {
        case .shortcut(let shortcut): shortcut.isModifierOnly
        case .click: true
        }
    }

    public var description: String {
        switch self {
        case .shortcut(let shortcut): shortcut.description
        case .click(.left): "Left Click"
        case .click(.right): "Right Click"
        case .click(.middle): "Middle Click"
        }
    }
}

extension PadAction: Codable {
    private enum CodingKeys: String, CodingKey { case shortcut, click }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let button = try c.decodeIfPresent(MouseButton.self, forKey: .click) {
            self = .click(button)
        } else {
            self = .shortcut(try c.decode(Shortcut.self, forKey: .shortcut))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .shortcut(let shortcut): try c.encode(shortcut, forKey: .shortcut)
        case .click(let button): try c.encode(button, forKey: .click)
        }
    }
}

/// An action, and how a button presses it: held down like a key from the button's press to its
/// release, or pressed and let go of at once as the button goes down.
public struct PadBinding: Hashable, Sendable {
    public var action: PadAction
    public var hold: Bool

    /// `hold` nil holds the action as it does by default.
    public init(_ action: PadAction, hold: Bool? = nil) {
        self.action = action
        self.hold = hold ?? action.holdsByDefault
    }
}

extension PadBinding: Codable {
    private enum CodingKeys: String, CodingKey { case hold }

    /// Saved as its action, with `hold` beside the action's own keys. One saved before bindings
    /// could hold or not holds as its action does by default.
    public init(from decoder: Decoder) throws {
        self.init(try PadAction(from: decoder),
                  hold: try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Bool.self, forKey: .hold))
    }

    public func encode(to encoder: Encoder) throws {
        try action.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(hold, forKey: .hold)
    }
}

extension Optional where Wrapped == PadBinding {
    /// What's bound, if anything. Binding another action holds it or not as that action does by
    /// default.
    public var action: PadAction? {
        get { self?.action }
        set { if newValue != self?.action { self = newValue.map { PadBinding($0) } } }
    }

    /// Whether what's bound is held. Nothing bound is never held.
    public var hold: Bool {
        get { self?.hold ?? false }
        set { self?.hold = newValue }
    }
}

/// A button along the tablet's top edge, which does what it's bound to when a finger presses it.
public struct PadButton: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    /// Shown on the tablet. Empty shows the action instead.
    public var label: String
    /// Nil does nothing.
    public var binding: PadBinding?

    /// `hold` nil holds the action as it does by default.
    public init(id: UUID = UUID(), label: String = "", action: PadAction? = nil, hold: Bool? = nil) {
        self.id = id
        self.label = label
        binding = action.map { PadBinding($0, hold: hold) }
    }

    public var action: PadAction? {
        get { binding.action }
        set { binding.action = newValue }
    }

    // Saved under "action", as buttons were before they could hold or not.
    private enum CodingKeys: String, CodingKey { case id, label, binding = "action" }

    /// What the tablet shows on it.
    public var title: String {
        let label = label.trimmingCharacters(in: .whitespaces)
        return label.isEmpty ? action?.description ?? "" : label
    }
}

/// Where the drawing area sits on the tablet, as fractions of the tablet's width and height, so it
/// survives a change of tablet or display. Its height follows from the display's shape.
public struct AreaPlacement: Codable, Hashable, Sendable {
    /// The area's top-left corner.
    public var x: Double
    public var y: Double
    public var width: Double

    public init(x: Double, y: Double, width: Double) {
        self.x = x
        self.y = y
        self.width = width
    }
}

/// Everything the user can choose about the tablet. Stored by the Mac app; the tablet only sees
/// the layout that follows from it.
public struct PadSettings: Codable, Hashable, Sendable {
    /// What each finger tap does, by how many fingers tap (`GestureConfig.tapFingers`). A count
    /// that's missing does nothing.
    public var taps: [Int: PadAction] = [2: .shortcut(.undo), 3: .shortcut(.redo)]
    /// What the pen's side button does. Nil does nothing.
    public var penButton: PadBinding? = PadBinding(.click(.right))
    /// Whether touching the tablet with the pen's tip clicks, or only moves the pointer.
    public var tipClicks = true
    /// Along the tablet's top edge: the first in the top-right corner, the rest to its left.
    public var buttons: [PadButton] = []
    /// Nil is the largest area that fits.
    public var area: AreaPlacement?

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case taps, penButton, tipClicks, buttons, area
    }

    // Every field is optional when decoding, so settings saved by an older version still load,
    // with defaults for what it didn't have.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = PadSettings()
        taps = try c.decodeIfPresent([Int: PadAction].self, forKey: .taps) ?? defaults.taps
        // A side button set to nothing is stored as null, which is different from a missing key.
        penButton = c.contains(.penButton) ? try c.decodeIfPresent(PadBinding.self, forKey: .penButton) : defaults.penButton
        tipClicks = try c.decodeIfPresent(Bool.self, forKey: .tipClicks) ?? defaults.tipClicks
        buttons = try c.decodeIfPresent([PadButton].self, forKey: .buttons) ?? defaults.buttons
        area = try c.decodeIfPresent(AreaPlacement.self, forKey: .area)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(taps, forKey: .taps)
        try c.encode(penButton, forKey: .penButton)
        try c.encode(tipClicks, forKey: .tipClicks)
        try c.encode(buttons, forKey: .buttons)
        try c.encodeIfPresent(area, forKey: .area)
    }
}

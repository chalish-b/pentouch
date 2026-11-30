import Foundation

/// A named set of settings, switched between by hand.
public struct Profile: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var settings: PadSettings

    public init(id: UUID = UUID(), name: String, settings: PadSettings) {
        self.id = id
        self.name = name
        self.settings = settings
    }

    /// What the pickers show: the name, or "Untitled" while it's blank.
    public var title: String {
        let name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Untitled" : name
    }
}

/// The profiles and which one is in use. There's always at least one, and the selected one is
/// always among them, so `settings` always has something to read and write.
public struct Profiles: Codable, Hashable, Sendable {
    public private(set) var all: [Profile]
    public private(set) var selectedID: UUID

    /// One profile, named "Default", with these settings: what a first launch starts with, and
    /// what settings saved before there were profiles become.
    public init(settings: PadSettings = PadSettings()) {
        let profile = Profile(name: "Default", settings: settings)
        all = [profile]
        selectedID = profile.id
    }

    public var selected: Profile { all[selectedIndex] }

    /// The selected profile's settings, which are the ones in use.
    public var settings: PadSettings {
        get { all[selectedIndex].settings }
        set { all[selectedIndex].settings = newValue }
    }

    /// The selected profile's name.
    public var name: String {
        get { all[selectedIndex].name }
        set { all[selectedIndex].name = newValue }
    }

    private var selectedIndex: Int { all.firstIndex { $0.id == selectedID }! }

    /// Does nothing for an id that isn't one of them.
    public mutating func select(_ id: UUID) {
        guard all.contains(where: { $0.id == id }) else { return }
        selectedID = id
    }

    /// Adds a copy of the selected profile, settings and all, right after it, and selects it. Its
    /// name is new, numbered the way Finder numbers copies: "Krita Copy", then "Krita Copy 2".
    public mutating func addCopy() {
        let base = "\(selected.title) Copy"
        let taken = Set(all.map(\.title))
        var name = base, number = 1
        while taken.contains(name) {
            number += 1
            name = "\(base) \(number)"
        }
        let copy = Profile(name: name, settings: settings)
        all.insert(copy, at: selectedIndex + 1)
        selectedID = copy.id
    }

    /// Deletes a profile. If it was the selected one, selects the one before it, or the next one if
    /// it was the first. Does nothing to the last one left, or to an id that isn't one of them.
    public mutating func delete(_ id: UUID) {
        guard all.count > 1, let index = all.firstIndex(where: { $0.id == id }) else { return }
        all.remove(at: index)
        if id == selectedID { selectedID = all[max(index - 1, 0)].id }
    }

    private enum CodingKeys: String, CodingKey { case all, selectedID }

    /// Fails on no profiles. A selection that isn't among them selects the first.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        all = try c.decode([Profile].self, forKey: .all)
        guard let first = all.first else {
            throw DecodingError.dataCorruptedError(forKey: .all, in: c, debugDescription: "No profiles")
        }
        let selected = try c.decodeIfPresent(UUID.self, forKey: .selectedID)
        selectedID = all.contains { $0.id == selected } ? selected! : first.id
    }
}

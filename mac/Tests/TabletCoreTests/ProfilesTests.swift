import Foundation
import Testing
@testable import TabletCore

private func settings(tipClicks: Bool) -> PadSettings {
    var s = PadSettings()
    s.tipClicks = tipClicks
    return s
}

@Test func newProfileCopiesTheSelectedOneAndIsSelected() {
    var profiles = Profiles(settings: settings(tipClicks: false))
    profiles.settings.area = AreaPlacement(x: 0.1, y: 0.2, width: 0.5)
    let first = profiles.selectedID
    profiles.addCopy()
    #expect(profiles.all.count == 2)
    #expect(profiles.selectedID != first)
    #expect(profiles.name == "Default Copy")
    #expect(profiles.settings == profiles.all[0].settings)
    // A copy, not shared: changing it leaves the original alone.
    profiles.settings.tipClicks = true
    #expect(profiles.all[0].settings.tipClicks == false)
}

@Test func newProfileGoesRightAfterTheSelectedOne() {
    var profiles = Profiles()
    profiles.addCopy()
    profiles.name = "B"
    profiles.select(profiles.all[0].id)
    profiles.addCopy()
    #expect(profiles.all.map(\.name) == ["Default", "Default Copy", "B"])
}

@Test func switchingChangesTheSettingsInUse() {
    var profiles = Profiles(settings: settings(tipClicks: true))
    profiles.addCopy()
    profiles.settings.tipClicks = false
    profiles.select(profiles.all[0].id)
    #expect(profiles.settings.tipClicks == true)
    profiles.select(UUID())
    #expect(profiles.selectedID == profiles.all[0].id)
}

@Test func deletingSelectsAProfileBeside() {
    var profiles = Profiles()
    profiles.addCopy()
    profiles.addCopy()
    let ids = profiles.all.map(\.id)
    profiles.select(ids[1])
    profiles.delete(ids[1])
    #expect(profiles.all.map(\.id) == [ids[0], ids[2]])
    #expect(profiles.selectedID == ids[0])
    profiles.delete(ids[0])
    #expect(profiles.selectedID == ids[2])
    // The last one stays.
    profiles.delete(ids[2])
    #expect(profiles.all.map(\.id) == [ids[2]])
}

@Test func deletingAnotherProfileKeepsTheSelection() {
    var profiles = Profiles()
    profiles.addCopy()
    let ids = profiles.all.map(\.id)
    profiles.delete(ids[0])
    #expect(profiles.all.map(\.id) == [ids[1]])
    #expect(profiles.selectedID == ids[1])
}

@Test func copiesGetNamesOfTheirOwn() {
    var profiles = Profiles()
    profiles.addCopy()
    profiles.select(profiles.all[0].id)
    profiles.addCopy()
    profiles.select(profiles.all[0].id)
    profiles.addCopy()
    #expect(profiles.all.map(\.name) == ["Default", "Default Copy 3", "Default Copy 2", "Default Copy"])
}

@Test func profilesSurviveTheRoundTrip() throws {
    var profiles = Profiles(settings: settings(tipClicks: false))
    profiles.addCopy()
    profiles.name = "Photoshop"
    profiles.settings.area = AreaPlacement(x: 0.3, y: 0.3, width: 0.2)
    let decoded = try JSONDecoder().decode(Profiles.self, from: JSONEncoder().encode(profiles))
    #expect(decoded == profiles)
}

@Test func unknownSelectionFallsBackToTheFirst() throws {
    let profile = Profile(name: "Krita", settings: PadSettings())
    let json = try JSONEncoder().encode(["all": [profile]])
    let decoded = try JSONDecoder().decode(Profiles.self, from: json)
    #expect(decoded.selectedID == profile.id)
}

@Test func noProfilesDoesNotDecode() {
    let json = Data(#"{"all": [], "selectedID": "\#(UUID().uuidString)"}"#.utf8)
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(Profiles.self, from: json) }
}

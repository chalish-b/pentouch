import CoreGraphics
import Testing
@testable import MacInput

/// A flag that isn't a modifier key's, which passes through as it is.
private let other = CGEventFlags.maskNonCoalesced

/// The bindings' modifiers go out as the left-hand keys, with the bits a keyboard sets for them.
@Test func modifiersAreTheLeftHandKeys() {
    #expect(CGEventFlags([.command, .shift]) == [.maskCommand, .maskShift, CGEventFlags(rawValue: 0x8 | 0x2)])
    #expect(CGEventFlags([.control, .option]) == [.maskControl, .maskAlternate, CGEventFlags(rawValue: 0x1 | 0x20)])
    #expect(CGEventFlags([]).isEmpty)
}

/// A stamped event carries the bindings' modifiers and the Mac keyboard's, and nothing left over
/// from before, and is marked as this process's.
@Test func stampedEventsCarryBothKeyboards() throws {
    let e = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 6, keyDown: true))
    e.flags = CGEventFlags([.option]).union(other)
    e.stamp([.command])
    #expect(e.flags == CGEventFlags([.command]).union(other).union(ModifierKeys.mac))
    #expect(e.getIntegerValueField(.eventSourceUserData) == ModifierTap.tag)
}

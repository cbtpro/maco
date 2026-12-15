import AppKit
import Carbon
import XCTest
@testable import Maco

private final class FixtureShortcutRegistrar: GlobalShortcutRegistering {
    var onPress: ((ShortcutAction) -> Void)?
    var values: [ShortcutAction: ShortcutChord] = [:]
    var rejected: ShortcutChord?
    func replace(_ chords: [ShortcutAction: ShortcutChord]) throws {
        if let rejected, chords.values.contains(rejected) { throw ShortcutFailure("occupied") }
        values = chords
    }
}
@MainActor
final class ShortcutSettingsTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!
    override func setUp() { super.setUp(); suite = "MacoShortcutTests." + UUID().uuidString; defaults = UserDefaults(suiteName: suite)! }
    override func tearDown() { defaults.removePersistentDomain(forName: suite); defaults = nil; super.tearDown() }
    func testDefaultsAreValidAndOnlyGlobalKeysAreRegistered() throws {
        try ShortcutSettings.validate(ShortcutSettings.defaultBindings)
        let registrar = FixtureShortcutRegistrar(), settings = ShortcutSettings(defaults: defaults, registrar: registrar)
        settings.start { _ in }
        XCTAssertEqual(Set(registrar.values.keys), [.showMaco, .showCalendar])
        XCTAssertEqual(settings.bindings[.calendar]?.display, "⌘5")
    }
    func testChangeDisableAndRestorePersistAcrossLaunches() {
        let settings = ShortcutSettings(defaults: defaults, registrar: FixtureShortcutRegistrar())
        let chord = ShortcutChord(key: "k", keyCode: 40, modifiers: [.command, .shift])
        XCTAssertTrue(settings.set(chord, for: .calendar)); XCTAssertTrue(settings.set(nil, for: .showMaco))
        let restored = ShortcutSettings(defaults: defaults, registrar: FixtureShortcutRegistrar())
        XCTAssertEqual(restored.bindings[.calendar], chord); XCTAssertNil(restored.bindings[.showMaco])
        XCTAssertTrue(restored.restoreDefaults())
        XCTAssertEqual(ShortcutSettings(defaults: defaults, registrar: FixtureShortcutRegistrar()).bindings, ShortcutSettings.defaultBindings)
    }
    func testDuplicateAndReservedKeysKeepExistingConfiguration() {
        let settings = ShortcutSettings(defaults: defaults, registrar: FixtureShortcutRegistrar())
        XCTAssertFalse(settings.set(settings.bindings[.overview], for: .calendar))
        XCTAssertNotNil(settings.error)
        for key in ["q", "w", "c", "v", "z", "m", "h"] {
            XCTAssertFalse(settings.set(.init(key: key, keyCode: 0, modifiers: [.command]), for: .calendar))
        }
        XCTAssertEqual(settings.bindings, ShortcutSettings.defaultBindings)
        XCTAssertNil(defaults.data(forKey: ShortcutSettings.storageKey))
    }
    func testInvalidBareKeyUnknownModifiersAndSingleGlobalModifierRejected() {
        let settings = ShortcutSettings(defaults: defaults, registrar: FixtureShortcutRegistrar())
        XCTAssertFalse(settings.set(.init(key: "k", keyCode: 40, modifiers: []), for: .calendar))
        XCTAssertFalse(settings.set(.init(key: "kk", keyCode: 40, modifiers: [.command]), for: .calendar))
        XCTAssertFalse(settings.set(.init(key: "k", keyCode: 40, modifiers: .init(rawValue: 0x101)), for: .calendar))
        XCTAssertFalse(settings.set(.init(key: "k", keyCode: 999, modifiers: [.command]), for: .calendar))
        XCTAssertFalse(settings.set(.init(key: "k", keyCode: 40, modifiers: [.command]), for: .showMaco))
    }
    func testOccupiedGlobalDoesNotPersistOrReplaceWorkingBinding() {
        let registrar = FixtureShortcutRegistrar(), settings = ShortcutSettings(defaults: defaults, registrar: registrar)
        settings.start { _ in }
        let chord = ShortcutChord(key: "k", keyCode: 40, modifiers: [.command, .option]); registrar.rejected = chord
        XCTAssertFalse(settings.set(chord, for: .showMaco))
        XCTAssertEqual(registrar.values[.showMaco], ShortcutAction.showMaco.defaultChord)
        XCTAssertEqual(settings.bindings[.showMaco], ShortcutAction.showMaco.defaultChord)
        XCTAssertNil(defaults.data(forKey: ShortcutSettings.storageKey))
    }
    func testRecordingSuspendsAndCancelRestoresGlobals() {
        let registrar = FixtureShortcutRegistrar(), settings = ShortcutSettings(defaults: defaults, registrar: registrar)
        settings.start { _ in }; let original = registrar.values
        settings.beginRecording(.calendar); XCTAssertEqual(settings.recording, .calendar); XCTAssertTrue(registrar.values.isEmpty)
        settings.endRecording(); XCTAssertNil(settings.recording); XCTAssertEqual(registrar.values, original)
    }
    func testCorruptAndConflictingSavedDataPreservedUntilExplicitReset() throws {
        for data in [Data("not json".utf8), Data(#"{"version":1,"bindings":{"calendar":{"key":"q","keyCode":12,"modifiers":{"rawValue":1}}}}"#.utf8)] {
            defaults.set(data, forKey: ShortcutSettings.storageKey)
            let settings = ShortcutSettings(defaults: defaults, registrar: FixtureShortcutRegistrar())
            XCTAssertNotNil(settings.error); XCTAssertEqual(settings.bindings, ShortcutSettings.defaultBindings)
            XCTAssertEqual(defaults.data(forKey: ShortcutSettings.storageKey), data)
            XCTAssertTrue(settings.restoreDefaults()); XCTAssertNil(settings.error)
        }
    }
    func testCaptureUsesBaseKeyEvenForControlCharacters() throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [.control, .option], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{03}", charactersIgnoringModifiers: "\u{03}", isARepeat: false, keyCode: 8))
        let chord = try XCTUnwrap(ShortcutChord.capture(event))
        XCTAssertEqual(chord.keyCode, 8); XCTAssertEqual(chord.modifiers, [.control, .option])
        XCTAssertTrue(chord.valid)
        let bare = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8))
        XCTAssertNil(ShortcutChord.capture(bare))
    }
    func testCarbonExclusiveRegistrationAndEventDelivery() throws {
        let registrar = CarbonShortcutRegistrar()
        let chord = ShortcutChord(key: "k", keyCode: 40, modifiers: [.command, .control, .option, .shift])
        do { try registrar.replace([.showCalendar: chord]) }
        catch { throw XCTSkip("OS could not reserve an isolated test hotkey: \(error.localizedDescription)") }
        defer { try? registrar.replace([:]) }
        // A second owner must not silently share an exclusive combination.
        do {
            let second = CarbonShortcutRegistrar()
            XCTAssertThrowsError(try second.replace([.showMaco: chord]))
        }
        var received: [ShortcutAction] = []; registrar.onPress = { received.append($0) }
        var event: EventRef?
        XCTAssertEqual(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, EventAttributes(kEventAttributeNone), &event), noErr)
        let value = try XCTUnwrap(event); defer { ReleaseEvent(value) }
        var id = EventHotKeyID(signature: 0x4D61636F, id: UInt32(try XCTUnwrap(ShortcutAction.allCases.firstIndex(of: .showCalendar))))
        XCTAssertEqual(SetEventParameter(value, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id), noErr)
        // Dispatches a typed Carbon event inside this isolated test host only;
        // it does not synthesize a desktop keypress or invoke production UI.
        XCTAssertEqual(SendEventToEventTargetWithOptions(value, GetEventDispatcherTarget(), OptionBits(kEventTargetDontPropagate)), noErr)
        XCTAssertEqual(received, [.showCalendar])
    }
    func testGlobalHandlerIsSuppressedWhileRecording() async {
        let registrar = FixtureShortcutRegistrar(), settings = ShortcutSettings(defaults: defaults, registrar: registrar)
        var received: [ShortcutAction] = []; settings.start { received.append($0) }
        registrar.onPress?(.showMaco); await Task.yield(); await Task.yield()
        XCTAssertEqual(received, [.showMaco])
        settings.beginRecording(.calendar); registrar.onPress?(.showCalendar); await Task.yield(); await Task.yield()
        XCTAssertEqual(received, [.showMaco])
    }
}

import AppKit
import Carbon
import SwiftUI

enum ShortcutAction: String, CaseIterable, Codable, Identifiable {
    case showMaco, showCalendar
    case overview, monitoring, storage, migrationTasks, cleanup, applications, developer
    case network, calendar, gantt, system, files, containers, automation, privacy, assistant, logs
    var id: String { rawValue }
    var isGlobal: Bool { self == .showMaco || self == .showCalendar }
    var section: AppSection? { self == .showCalendar ? .calendar : AppSection(rawValue: rawValue) }
    var title: String {
        if self == .showMaco { return L10n.tr("打开 Maco") }
        if self == .showCalendar { return L10n.tr("打开日历") }
        return section?.title ?? rawValue
    }
    var defaultChord: ShortcutChord? {
        if self == .showMaco { return .init(key: "m", keyCode: 46, modifiers: [.control, .option]) }
        if self == .showCalendar { return .init(key: "c", keyCode: 8, modifiers: [.control, .option]) }
        let defaults: [ShortcutAction: (String, UInt32)] = [.overview:("1",18), .monitoring:("2",19), .storage:("3",20), .cleanup:("4",21), .calendar:("5",23), .gantt:("6",22), .containers:("7",26), .automation:("8",28), .logs:("9",25)]
        return defaults[self].map { .init(key: $0.0, keyCode: $0.1, modifiers: [.command]) }
    }
}

struct ShortcutModifiers: OptionSet, Codable, Hashable {
    let rawValue: UInt32
    static let command = Self(rawValue: 1), option = Self(rawValue: 2), control = Self(rawValue: 4), shift = Self(rawValue: 8)
    static let all: Self = [.command, .option, .control, .shift]
    init(rawValue: UInt32) { self.rawValue = rawValue }
    init(_ flags: NSEvent.ModifierFlags) {
        var value: Self = []
        if flags.contains(.command) { value.insert(.command) }; if flags.contains(.option) { value.insert(.option) }
        if flags.contains(.control) { value.insert(.control) }; if flags.contains(.shift) { value.insert(.shift) }
        self = value
    }
    var swiftUI: SwiftUI.EventModifiers {
        var value: SwiftUI.EventModifiers = []
        if contains(.command) { value.insert(.command) }; if contains(.option) { value.insert(.option) }
        if contains(.control) { value.insert(.control) }; if contains(.shift) { value.insert(.shift) }
        return value
    }
    var carbon: UInt32 {
        var value: UInt32 = 0
        if contains(.command) { value |= UInt32(cmdKey) }; if contains(.option) { value |= UInt32(optionKey) }
        if contains(.control) { value |= UInt32(controlKey) }; if contains(.shift) { value |= UInt32(shiftKey) }
        return value
    }
    var label: String { (contains(.control) ? "⌃" : "") + (contains(.option) ? "⌥" : "") + (contains(.shift) ? "⇧" : "") + (contains(.command) ? "⌘" : "") }
}

struct ShortcutChord: Codable, Hashable {
    var key: String
    var keyCode: UInt32
    var modifiers: ShortcutModifiers
    var display: String { modifiers.label + key.uppercased() }
    // Letter/digit combinations remain easy to discover in native menus and avoid
    // Return/Escape/Delete, which keep their dialog and text editing semantics.
    var valid: Bool {
        key.utf8.count == 1 && key.range(of: "^[a-z0-9]$", options: .regularExpression) != nil && keyCode <= 126 &&
        modifiers.rawValue & ~ShortcutModifiers.all.rawValue == 0 && !modifiers.intersection([.command, .control]).isEmpty
    }
    func conflicts(with other: Self) -> Bool { modifiers == other.modifiers && (key == other.key || keyCode == other.keyCode) }
    static func capture(_ event: NSEvent) -> Self? {
        // Control can change charactersIgnoringModifiers to an ASCII control code;
        // obtain the unmodified base key from the current keyboard layout instead.
        guard let key = baseKey(event) else { return nil }
        let result = Self(key: key, keyCode: UInt32(event.keyCode), modifiers: .init(event.modifierFlags))
        return result.valid ? result : nil
    }
    private static func baseKey(_ event: NSEvent) -> String? {
        let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource().takeRetainedValue()
        guard let data = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let layoutData = Unmanaged<CFData>.fromOpaque(data).takeUnretainedValue()
        let layout = unsafeBitCast(CFDataGetBytePtr(layoutData), to: UnsafePointer<UCKeyboardLayout>.self)
        var dead: UInt32 = 0, length = 0, characters = [UniChar](repeating: 0, count: 4)
        guard UCKeyTranslate(layout, event.keyCode, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &characters) == noErr, length == 1 else { return nil }
        return String(utf16CodeUnits: characters, count: length).lowercased()
    }
}

protocol GlobalShortcutRegistering: AnyObject {
    var onPress: ((ShortcutAction) -> Void)? { get set }
    func replace(_ chords: [ShortcutAction: ShortcutChord]) throws
}

/// Carbon registers only explicit key combinations, without monitoring other apps'
/// keystrokes or requesting Accessibility / Input Monitoring access.
final class CarbonShortcutRegistrar: GlobalShortcutRegistering {
    var onPress: ((ShortcutAction) -> Void)?
    private var handler: EventHandlerRef?
    private var registrations: [ShortcutAction: EventHotKeyRef] = [:]
    private var active: [ShortcutAction: ShortcutChord] = [:]
    private static let signature: OSType = 0x4D61636F // Maco
    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == CarbonShortcutRegistrar.signature, Int(id.id) < ShortcutAction.allCases.count else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<CarbonShortcutRegistrar>.fromOpaque(context).takeUnretainedValue()
            owner.onPress?(ShortcutAction.allCases[Int(id.id)])
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
    func replace(_ chords: [ShortcutAction: ShortcutChord]) throws {
        let old = active
        unregister()
        do { try register(chords); active = chords }
        catch { unregister(); try? register(old); active = old; throw error }
    }
    private func register(_ chords: [ShortcutAction: ShortcutChord]) throws {
        guard chords.isEmpty || handler != nil else { throw ShortcutFailure(L10n.tr("无法注册全局快捷键，请重新打开 Maco。")) }
        for action in ShortcutAction.allCases {
            guard let chord = chords[action] else { continue }
            var reference: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: UInt32(ShortcutAction.allCases.firstIndex(of: action)!))
            let status = RegisterEventHotKey(chord.keyCode, chord.modifiers.carbon, id, GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &reference)
            guard status == noErr, let reference else { throw ShortcutFailure(L10n.format("快捷键 %@ 已被系统或其他应用占用，请更换。", chord.display)) }
            registrations[action] = reference
        }
    }
    private func unregister() { registrations.values.forEach { UnregisterEventHotKey($0) }; registrations.removeAll() }
    deinit { unregister(); if let handler { RemoveEventHandler(handler) } }
}
struct ShortcutFailure: LocalizedError {
    var errorDescription: String? { message }
    let message: String
    init(_ message: String) { self.message = message }
}

@MainActor
final class ShortcutSettings: ObservableObject {
    static let shared = ShortcutSettings()
    static let storageKey = "maco.keyboard-shortcuts.v1"
    private struct Document: Codable { var version = 1; var bindings: [String: ShortcutChord] }
    @Published private(set) var bindings: [ShortcutAction: ShortcutChord]
    @Published private(set) var error: String?
    @Published private(set) var recording: ShortcutAction?
    private let defaults: UserDefaults
    private let registrar: GlobalShortcutRegistering
    private var started = false
    private var perform: ((ShortcutAction) -> Void)?
    init(defaults: UserDefaults = .standard, registrar: GlobalShortcutRegistering? = nil) {
        self.defaults = defaults
        self.registrar = registrar ?? CarbonShortcutRegistrar()
        bindings = Self.defaultBindings
        if let data = defaults.data(forKey: Self.storageKey) {
            do {
                let doc = try JSONDecoder().decode(Document.self, from: data)
                guard doc.version == 1 else { throw ShortcutFailure(L10n.tr("快捷键配置版本不受支持。")) }
                let loaded = Dictionary(uniqueKeysWithValues: doc.bindings.compactMap { id, chord in ShortcutAction(rawValue: id).map { ($0, chord) } })
                try Self.validate(loaded); bindings = loaded
            } catch { self.error = L10n.tr("快捷键配置无法读取，已使用默认值。原配置保留，可恢复默认后重新设置。") }
        }
    }
    static var defaultBindings: [ShortcutAction: ShortcutChord] { Dictionary(uniqueKeysWithValues: ShortcutAction.allCases.compactMap { a in a.defaultChord.map { (a, $0) } }) }
    func start(perform: @escaping (ShortcutAction) -> Void) {
        self.perform = perform
        guard !started else { return }; started = true
        registrar.onPress = { [weak self] action in Task { @MainActor in
            guard let self, self.recording == nil else { return }; self.perform?(action)
        } }
        do { try registrar.replace(globals(bindings)) } catch { self.error = error.localizedDescription }
    }
    func beginRecording(_ action: ShortcutAction) {
        guard recording == nil else { return }
        do { if started { try registrar.replace([:]) }; error = nil; recording = action }
        catch { self.error = error.localizedDescription }
    }
    func endRecording() {
        guard recording != nil else { return }
        recording = nil
        if started { do { try registrar.replace(globals(bindings)) } catch { self.error = error.localizedDescription } }
    }
    @discardableResult func set(_ chord: ShortcutChord?, for action: ShortcutAction) -> Bool {
        var next = bindings; next[action] = chord
        return apply(next)
    }
    @discardableResult func restoreDefaults() -> Bool { apply(Self.defaultBindings) }
    private func apply(_ next: [ShortcutAction: ShortcutChord]) -> Bool {
        do {
            try Self.validate(next)
            let data = try JSONEncoder().encode(Document(bindings: Dictionary(uniqueKeysWithValues: next.map { ($0.key.rawValue, $0.value) })))
            // Register before saving, so an occupied global combination never replaces
            // the user's existing working configuration.
            if started { try registrar.replace(globals(next)) }
            defaults.set(data, forKey: Self.storageKey); bindings = next; error = nil
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    private func globals(_ values: [ShortcutAction: ShortcutChord]) -> [ShortcutAction: ShortcutChord] { values.filter { $0.key.isGlobal } }
    static func validate(_ values: [ShortcutAction: ShortcutChord]) throws {
        for action in ShortcutAction.allCases {
            guard let chord = values[action] else { continue }
            guard chord.valid else { throw ShortcutFailure(L10n.tr("请使用 Command 或 Control，加字母或数字；可同时按 Option、Shift。")) }
            if action.isGlobal && chord.modifiers.rawValue.nonzeroBitCount < 2 { throw ShortcutFailure(L10n.tr("全局快捷键至少需要两个修饰键。")) }
            let reserved = ["q", "w", "m", "h", "a", "c", "v", "x", "z", "s", "o", "n", "f", "p"]
            if chord.modifiers == .command && reserved.contains(chord.key) || chord.modifiers == [.command, .shift] && ["z", "s"].contains(chord.key) || chord.modifiers == [.command, .option] && ["h", "w", "m"].contains(chord.key) || chord.modifiers == [.command, .option, .shift] && chord.key == "i" {
                throw ShortcutFailure(L10n.tr("此组合保留给系统、编辑或窗口操作，请更换。"))
            }
            for other in ShortcutAction.allCases where other != action {
                if let existing = values[other], chord.conflicts(with: existing) { throw ShortcutFailure(L10n.format("与“%@”的快捷键冲突，请更换。", other.title)) }
            }
        }
    }
}

struct MacoShortcutCommands: Commands {
    @ObservedObject var settings: ShortcutSettings
    @ObservedObject var coordinator: AppCoordinator
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        CommandMenu(L10n.tr("前往")) {
            ForEach(ShortcutAction.allCases.filter { !$0.isGlobal }) { action in
                if let chord = settings.bindings[action], settings.recording == nil {
                    Button(action.title) { navigate(action) }
                        .keyboardShortcut(KeyEquivalent(Character(chord.key)), modifiers: chord.modifiers.swiftUI)
                } else { Button(action.title) { navigate(action) } }
            }
        }
    }
    private func navigate(_ action: ShortcutAction) {
        // A modal review must finish before changing the page behind it.
        guard NSApp.modalWindow == nil, !NSApp.windows.contains(where: { $0.attachedSheet != nil }) else { return }
        coordinator.selection = action.section
        openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true)
    }
}

struct ShortcutActivationHost: ViewModifier {
    @ObservedObject var settings: ShortcutSettings
    @ObservedObject var coordinator: AppCoordinator
    @Environment(\.openWindow) private var openWindow
    func body(content: Content) -> some View {
        content.onAppear {
            settings.start { action in
                guard NSApp.modalWindow == nil, !NSApp.windows.contains(where: { $0.attachedSheet != nil }) else { return }
                if let section = action.section { coordinator.selection = section }
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
}

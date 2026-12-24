import SwiftUI
import Carbon.HIToolbox

// MARK: - Keyboard shortcuts

/// Single-key editor commands. Each has a default key that the Keyboard settings can change.
enum EditorCommand: String, CaseIterable, Identifiable, Codable {
    case select, blade, framing, text
    case shuttleBack, shuttleStop, shuttleForward
    case nudgeBack, nudgeForward
    case timelineOut, timelineIn, fit
    case addStep

    var id: String { rawValue }

    var title: String {
        switch self {
        case .select: "Select and move tool"
        case .blade: "Blade tool"
        case .framing: "Framing tool"
        case .text: "Text tool"
        case .shuttleBack: "Play backward (J)"
        case .shuttleStop: "Stop (K)"
        case .shuttleForward: "Play forward (L)"
        case .nudgeBack: "Nudge earlier"
        case .nudgeForward: "Nudge later"
        case .timelineOut: "Zoom timeline out"
        case .timelineIn: "Zoom timeline in"
        case .fit: "Fit timeline"
        case .addStep: "Add step at playhead"
        }
    }

    var group: String {
        switch self {
        case .select, .blade, .framing, .text: "Tools"
        case .shuttleBack, .shuttleStop, .shuttleForward: "Playback"
        default: "Timeline"
        }
    }

    var defaultKey: String {
        switch self {
        case .select: "v"
        case .blade: "c"
        case .framing: "z"
        case .text: "t"
        case .shuttleBack: "j"
        case .shuttleStop: "k"
        case .shuttleForward: "l"
        case .nudgeBack: ","
        case .nudgeForward: "."
        case .timelineOut: "-"
        case .timelineIn: "="
        case .fit: "\\"
        case .addStep: "s"
        }
    }

    /// Commands where ⇧ makes a bigger step, so the shifted character also counts.
    var takesShift: Bool { self == .nudgeBack || self == .nudgeForward }
}

/// Which key runs each editor command. Saved in user defaults.
@MainActor
final class KeyMap: ObservableObject {
    static let shared = KeyMap()
    private let storageKey = "editor.keys"
    @Published private(set) var keys: [EditorCommand: String] = [:]

    init() {
        let saved = UserDefaults.standard.dictionary(forKey: storageKey) as? [String: String] ?? [:]
        for command in EditorCommand.allCases {
            keys[command] = saved[command.rawValue] ?? command.defaultKey
        }
    }

    func key(_ command: EditorCommand) -> String { keys[command] ?? "" }

    /// The key as people read it: "V", ",", or "None".
    func label(_ command: EditorCommand) -> String {
        let k = key(command)
        return k.isEmpty ? "None" : Self.display(k)
    }

    static func display(_ key: String) -> String {
        switch key {
        case "\\": "\\"
        case "-": "−"
        default: key.uppercased()
        }
    }

    /// The command a typed character runs. Shifted punctuation counts as its unshifted key.
    func command(for characters: String) -> EditorCommand? {
        let c = Self.unshifted(characters.lowercased())
        return EditorCommand.allCases.first { !key($0).isEmpty && key($0) == c }
    }

    static func unshifted(_ c: String) -> String {
        switch c {
        case "<": ","
        case ">": "."
        case "_": "-"
        case "+": "="
        case "|": "\\"
        default: c
        }
    }

    /// Assigns a key. Returns the command that had it before, which loses it.
    @discardableResult
    func set(_ command: EditorCommand, to key: String) -> EditorCommand? {
        let k = Self.unshifted(key.lowercased())
        let previous = EditorCommand.allCases.first { $0 != command && self.key($0) == k }
        if let previous { keys[previous] = "" }
        keys[command] = k
        save()
        return previous
    }

    func reset() {
        for command in EditorCommand.allCases { keys[command] = command.defaultKey }
        save()
    }

    private func save() {
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: keys.map { ($0.key.rawValue, $0.value) }), forKey: storageKey)
    }
}

// MARK: - Settings window

struct SettingsView: View {
    @AppStorage("settings.tab") private var tab = "general"

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }.tag("general")
            RecordingSettings()
                .tabItem { Label("Recording", systemImage: "record.circle") }.tag("recording")
            AudioSettings()
                .tabItem { Label("Microphone", systemImage: "mic") }.tag("audio")
            VideoSettings()
                .tabItem { Label("Camera", systemImage: "video") }.tag("video")
            KeyboardSettings()
                .tabItem { Label("Keyboard", systemImage: "keyboard") }.tag("keyboard")
        }
        .frame(width: 560, height: 580)
    }
}

struct GeneralSettings: View {
    @ObservedObject private var editor = EditorModel.shared
    @AppStorage("autosave") private var autosave = true

    var body: some View {
        Form {
            Section {
                Toggle("Autosave projects", isOn: $autosave)
                Text("Saves a couple of seconds after each change, and when you switch apps or quit. A project you haven't saved yet goes to Movies › demo it, beside its recordings. ⌘S still saves, and undo still works after a save.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Timeline") {
                Toggle("Snap to nearby edges while dragging", isOn: $editor.snapping)
                Text("Clips and their edges stick to the playhead and other edges. Hold ⌘ while dragging to do the opposite.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }
}

/// What the capture bar's Options menu sets, in one place: the screen side of recording.
struct RecordingSettings: View {
    @ObservedObject private var model = CaptureCoordinator.shared.model

    var body: some View {
        Form {
            Section("Screen") {
                Toggle("Count down 3 seconds before recording", isOn: $model.countdownEnabled)
                Toggle("Show the cursor in the recording", isOn: $model.showCursor)
            }
            Section {
                Toggle("Log clicks", isOn: $model.logClicks)
                Toggle("Log shortcuts", isOn: $model.logShortcuts)
            } header: { Text("Input") } footer: {
                Text("Clicks and shortcuts are saved beside the recording so the editor can show them. Typed text is never kept.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Sound") {
                Toggle("Record computer sound", isOn: $model.systemAudio)
            }
            Section("Files") {
                Button("Show Recordings in Finder") {
                    let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("demo it", isDirectory: true)
                    try? FileManager.default.createDirectory(at: movies, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(movies)
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct KeyboardSettings: View {
    @ObservedObject private var keymap = KeyMap.shared
    @State private var recording: EditorCommand?
    @State private var notice = ""
    @FocusState private var listening: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Editor shortcuts are single keys. Click a shortcut, then press the new key. Esc cancels, and Delete clears it.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Form {
                ForEach(["Tools", "Playback", "Timeline"], id: \.self) { group in
                    Section(group) {
                        ForEach(EditorCommand.allCases.filter { $0.group == group }) { command in
                            row(command)
                        }
                    }
                }
                CaptureShortcutSettings()
            }
            .formStyle(.grouped)
            HStack {
                Text(notice).font(.callout).foregroundStyle(.orange).accessibilityLabel(notice)
                Spacer()
                Button("Reset to Defaults") { keymap.reset(); CaptureKeys.shared.reset(); notice = ""; recording = nil }
            }
            Text("Space plays, ← and → step a frame (⇧ for 10) or move what you last clicked in the preview, and Delete removes the selection. These don't change.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .focusable(recording != nil)
        .focusEffectDisabled()
        .focused($listening)
        .onKeyPress(phases: .down) { press in
            guard let command = recording else { return .ignored }
            if press.key == .escape { recording = nil; return .handled }
            if press.key == .delete || press.key == .deleteForward {
                keymap.set(command, to: "")
                recording = nil
                notice = "\(command.title) has no shortcut now."
                return .handled
            }
            let c = press.characters
            guard c.count == 1, let scalar = c.unicodeScalars.first, scalar.properties.isASCIIHexDigit || (scalar.value > 32 && scalar.value < 127) else {
                notice = "Use a letter, number or punctuation key."
                return .handled
            }
            if let lost = keymap.set(command, to: c) {
                notice = "\(KeyMap.display(KeyMap.unshifted(c.lowercased()))) moved from \(lost.title), which has no shortcut now."
            } else {
                notice = ""
            }
            recording = nil
            return .handled
        }
    }

    private func row(_ command: EditorCommand) -> some View {
        let active = recording == command
        return LabeledContent(command.title) {
            Button {
                recording = active ? nil : command
                notice = ""
                listening = recording != nil
            } label: {
                Text(active ? "Press a key…" : keymap.label(command))
                    .font(.system(size: 12, weight: .semibold).monospaced())
                    .frame(minWidth: 90)
            }
            .buttonStyle(.bordered)
            .tint(active ? .accentColor : nil)
            .accessibilityLabel("\(command.title) shortcut")
            .accessibilityValue(active ? "Waiting for a key" : keymap.label(command))
            .accessibilityHint("Press to change, then type the new key")
        }
    }
}

// MARK: - Capture shortcuts

/// Global shortcuts that work in any app while the capture bar is open. Each needs ⌘, ⌃ or ⌥.
enum CaptureCommand: String, CaseIterable, Identifiable {
    case record, clipBreak, pause, mute
    var id: String { rawValue }
    var title: String {
        switch self {
        case .record: "Record, stop, or cancel the countdown"
        case .clipBreak: "Clip break"
        case .pause: "Pause or resume"
        case .mute: "Mute or unmute the mic"
        }
    }
    var defaultShortcut: CaptureShortcut {
        switch self {
        case .record: CaptureShortcut(code: UInt16(kVK_ANSI_R), modifiers: [.command, .shift], key: "R")
        case .clipBreak: CaptureShortcut(code: UInt16(kVK_ANSI_B), modifiers: [.command, .shift], key: "B")
        case .pause: CaptureShortcut(code: UInt16(kVK_ANSI_P), modifiers: [.command, .shift], key: "P")
        case .mute: CaptureShortcut(code: UInt16(kVK_ANSI_M), modifiers: [.command, .option], key: "M")
        }
    }
}

struct CaptureShortcut: Codable, Equatable {
    var code: UInt16
    var flags: UInt
    var key: String

    init(code: UInt16, modifiers: NSEvent.ModifierFlags, key: String) {
        self.code = code
        self.flags = modifiers.intersection([.command, .option, .control, .shift]).rawValue
        self.key = key.uppercased()
    }

    var modifiers: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: flags) }

    /// "⌘⇧R", in the order macOS menus use.
    var label: String { InputLog.modifierLabel(modifiers) + key }

    /// Carbon modifier bits for RegisterEventHotKey.
    var carbonModifiers: Int {
        var m = 0
        if modifiers.contains(.command) { m |= cmdKey }
        if modifiers.contains(.option) { m |= optionKey }
        if modifiers.contains(.control) { m |= controlKey }
        if modifiers.contains(.shift) { m |= shiftKey }
        return m
    }
}

@MainActor
final class CaptureKeys: ObservableObject {
    static let shared = CaptureKeys()
    private let storageKey = "capture.keys"
    @Published private(set) var shortcuts: [CaptureCommand: CaptureShortcut?] = [:]

    init() {
        let saved = (UserDefaults.standard.data(forKey: storageKey))
            .flatMap { try? JSONDecoder().decode([String: CaptureShortcut?].self, from: $0) } ?? [:]
        for command in CaptureCommand.allCases {
            shortcuts[command] = saved[command.rawValue] ?? command.defaultShortcut
        }
    }

    func shortcut(_ command: CaptureCommand) -> CaptureShortcut? { shortcuts[command] ?? nil }

    /// "⌘⇧R", or "None".
    func label(_ command: CaptureCommand) -> String { shortcut(command)?.label ?? "None" }

    /// ", ⌘⇧R" for help text, or nothing when there's no shortcut.
    func suffix(_ command: CaptureCommand) -> String { shortcut(command).map { ", \($0.label)" } ?? "" }

    /// Assigns a shortcut (nil clears it). Returns the command that had it before, which loses it.
    @discardableResult
    func set(_ command: CaptureCommand, to shortcut: CaptureShortcut?) -> CaptureCommand? {
        var previous: CaptureCommand?
        if let shortcut {
            previous = CaptureCommand.allCases.first { $0 != command && self.shortcut($0).map { $0.code == shortcut.code && $0.flags == shortcut.flags } == true }
            if let previous { shortcuts[previous] = .some(nil) }
        }
        shortcuts[command] = .some(shortcut)
        save()
        return previous
    }

    func reset() {
        for command in CaptureCommand.allCases { shortcuts[command] = command.defaultShortcut }
        save()
    }

    private func save() {
        let plain = Dictionary(uniqueKeysWithValues: shortcuts.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(plain) { UserDefaults.standard.set(data, forKey: storageKey) }
        NotificationCenter.default.post(name: .demoItCaptureKeysChanged, object: nil)
    }
}

extension Notification.Name {
    static let demoItCaptureKeysChanged = Notification.Name("demoItCaptureKeysChanged")
}

/// Keyboard settings rows for the capture shortcuts. Click, then press the new combination.
struct CaptureShortcutSettings: View {
    @ObservedObject private var keys = CaptureKeys.shared
    @State private var recording: CaptureCommand?
    @State private var monitor: Any?
    @State private var notice = ""

    var body: some View {
        Section {
            ForEach(CaptureCommand.allCases) { row($0) }
            if !notice.isEmpty {
                Text(notice).font(.callout).foregroundStyle(.orange).accessibilityLabel(notice)
            }
        } header: {
            Text("Capture bar")
        } footer: {
            Text("These work in any app while the capture bar is open, so each needs ⌘, ⌃ or ⌥.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onDisappear { stop() }
    }

    private func row(_ command: CaptureCommand) -> some View {
        let active = recording == command
        return LabeledContent(command.title) {
            Button {
                if active { stop() } else { start(command) }
            } label: {
                Text(active ? "Press keys…" : keys.label(command))
                    .font(.system(size: 12, weight: .semibold).monospaced())
                    .frame(minWidth: 90)
            }
            .buttonStyle(.bordered)
            .tint(active ? .accentColor : nil)
            .accessibilityLabel("\(command.title) shortcut")
            .accessibilityValue(active ? "Waiting for keys" : keys.label(command))
            .accessibilityHint("Press to change, then press the new combination. Escape cancels, Delete clears.")
        }
    }

    private func start(_ command: CaptureCommand) {
        stop()
        recording = command
        notice = ""
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { handle(event) }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
    }

    private func handle(_ event: NSEvent) {
        guard let command = recording else { return }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == UInt16(kVK_Escape) && flags.isEmpty { stop(); return }
        if (event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete)) && flags.isEmpty {
            keys.set(command, to: nil)
            notice = "\(command.title) has no shortcut now."
            stop()
            return
        }
        guard !flags.intersection([.command, .option, .control]).isEmpty else {
            notice = "Hold ⌘, ⌃ or ⌥ with the key."
            return
        }
        let key = (event.charactersIgnoringModifiers ?? "").trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { notice = "Use a letter, number or punctuation key."; return }
        let shortcut = CaptureShortcut(code: event.keyCode, modifiers: flags, key: key)
        if let lost = keys.set(command, to: shortcut) {
            notice = "\(shortcut.label) moved from \(lost.title), which has no shortcut now."
        } else {
            notice = ""
        }
        stop()
    }
}

extension Optional where Wrapped == String {
    var orEmpty: String { self ?? "" }
}

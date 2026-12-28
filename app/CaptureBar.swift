import AppKit
import AVFoundation
import SwiftUI

// MARK: - Moving the bar

/// Drags the capture bar with the pointer.
private struct BarDrag: ViewModifier {
    @State private var start: (mouse: CGPoint, origin: CGPoint)?
    func body(content: Content) -> some View {
        content.gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { _ in
                let mouse = NSEvent.mouseLocation
                if start == nil { start = (mouse, CaptureCoordinator.shared.barOrigin) }
                guard let start else { return }
                CaptureCoordinator.shared.moveBar(by: CGSize(width: mouse.x - start.mouse.x, height: mouse.y - start.mouse.y),
                                                  from: start.origin)
            }
            .onEnded { _ in start = nil })
    }
}

/// Takes the first click even though the bar's window is never the active one, so a control works on the
/// first press instead of the press only waking the bar.
final class BarHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The handle and logo at the left of the bar.
private struct BarGrip: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal")
                .rotationEffect(.degrees(90))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 14)
            BrandMark(height: 30)
        }
        .padding(.leading, 6)
        .frame(height: HUDMetrics.control)
        .contentShape(Rectangle())
        .modifier(BarDrag())
        .help("Drag to move the bar")
        .accessibilityElement()
        .accessibilityLabel("Move capture bar")
        .accessibilityHint("Drag to move the bar")
        .accessibilityAction(named: "Move to bottom center") { CaptureCoordinator.shared.resetBar() }
    }
}

/// The bar's empty background, which also moves the bar. It's under every control and gap, so a click that
/// misses a button lands on the bar and never on whatever is behind it.
private struct BarDragArea: View {
    var body: some View {
        Color.clear.contentShape(Rectangle()).modifier(BarDrag()).accessibilityHidden(true)
    }
}

// MARK: - Parts

private enum HUDMetrics {
    static let bar: CGFloat = 60
    /// Every control is this tall, and at least 28 wide.
    static let control: CGFloat = 44
    static let arrow: CGFloat = 30
    static let radius: CGFloat = 18
}

/// Every button in the bar: the whole rectangle takes the click, and it lights up under the pointer, so it's
/// clear what a click will hit.
struct HUDButtonStyle: ButtonStyle {
    var fill: Color?
    var selected = false

    func makeBody(configuration: Configuration) -> some View { HUDButtonBody(configuration: configuration, fill: fill, selected: selected) }

    private struct HUDButtonBody: View {
        let configuration: Configuration
        let fill: Color?
        let selected: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
            let lift = !enabled ? 0 : configuration.isPressed ? 0.24 : hovering ? 0.13 : 0
            configuration.label
                .frame(minWidth: HUDMetrics.arrow)
                .frame(height: HUDMetrics.control)
                .background {
                    ZStack {
                        shape.fill(fill ?? .white.opacity(selected ? 0.18 : 0))
                        shape.fill(.white.opacity(lift))
                    }
                }
                .overlay {
                    if contrast == .increased && (fill != nil || selected) { shape.strokeBorder(.white.opacity(0.9), lineWidth: 1.5) }
                }
                .contentShape(.rect)
                .onHover { hovering = $0 }
        }
    }
}

/// A source button and its arrow, joined in one outline: the arrow is a full-height target of its own.
struct HUDSplit<Main: View, Items: View>: View {
    let label: String
    let help: String
    @ViewBuilder var main: Main
    @ViewBuilder var items: Items

    var body: some View {
        HStack(spacing: 0) {
            main
            Rectangle().fill(.white.opacity(0.14)).frame(width: 1, height: 22).accessibilityHidden(true)
            Menu { items } label: { HUDArrow() }
                .menuStyle(.button)
                .buttonStyle(HUDButtonStyle())
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(label)
                .help(help)
        }
        .background(.white.opacity(0.07), in: .rect(cornerRadius: 11, style: .continuous))
    }
}

struct HUDArrow: View {
    var body: some View {
        Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
            .frame(width: HUDMetrics.arrow, height: HUDMetrics.control)
            .contentShape(.rect)
    }
}

private struct HUDDivider: View {
    var body: some View {
        Rectangle().fill(.white.opacity(0.18)).frame(width: 1, height: 28).padding(.horizontal, 4).accessibilityHidden(true)
    }
}

// MARK: - The HUD

struct CaptureHUD: View {
    @ObservedObject var model: CaptureModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            if case .countdown(let n) = model.phase { countdown(n) }
            if let message = model.message { notice(message) }
            if let note = model.micNote { micNote(note) }
            if let gate = model.gate { gateCard(gate) }
            bar
        }
        // Room below for the bar's shadow, which the window would otherwise cut off.
        .padding(.bottom, 40)
        // The bar's panel never becomes the key window (it mustn't take focus from the app being
        // recorded), so draw its controls as active rather than dimmed.
        .environment(\.controlActiveState, .key)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    /// One attached bar. Its parts change with the phase; its surface, height and place don't.
    private var bar: some View {
        HStack(spacing: 4) {
            BarGrip()
            switch model.phase {
            case .idle, .countdown: setup
            case .finishing where model.savingSlowly: saving
            default: controls
            }
        }
        .padding(8)
        .frame(height: HUDMetrics.bar)
        .fixedSize()
        .background(BarDragArea())
        .hudGlass(RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous))
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.3), value: model.isCapturing)
        .hudDepth()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Capture bar")
    }

    // Before recording: close, what to record, sources, Record.
    @ViewBuilder private var setup: some View {
        Button { model.close() } label: { Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).frame(width: 34) }
            .buttonStyle(HUDButtonStyle())
            .accessibilityLabel("Close")
            .help("Close")
        HUDDivider()
        if model.narrating {
            Label("From the playhead", systemImage: "play.rectangle")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .help("The screen is off: the edit plays silently while you record, and the takes land at the playhead.")
            Menu {
                Toggle("Countdown 3 s", isOn: $model.countdownEnabled)
            } label: { optionsLabel }
                .modifier(BarMenu())
                .accessibilityLabel("Options")
        } else {
            HStack(spacing: 2) {
                ForEach(CaptureArea.allCases) { option in
                    Button { model.area = option } label: {
                        Image(systemName: option.symbol).font(.system(size: 15, weight: .medium)).frame(width: 38)
                    }
                    .buttonStyle(HUDButtonStyle(selected: model.area == option))
                    .accessibilityLabel(option.label)
                    .accessibilityAddTraits(model.area == option ? .isSelected : [])
                    .help(option.label)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Capture area")
            Menu { areaMenu } label: {
                HStack(spacing: 6) {
                    Text(areaTitle).font(.system(size: 13, weight: .medium)).lineLimit(1).frame(maxWidth: 170)
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
                }
                .padding(.horizontal, 10)
                .frame(height: HUDMetrics.control)
                .contentShape(.rect)
            }
            .modifier(BarMenu())
            .accessibilityLabel("What to record, \(areaTitle)")
            .help("Choose a display, window or region size")
            Menu { optionsMenu } label: { optionsLabel }
                .modifier(BarMenu())
                .accessibilityLabel("Options")
                .help("Countdown, cursor, clicks and shortcuts")
        }
        HUDDivider()
        SourceButtons(model: model)
        HUDDivider()
        Button(action: model.recordOrStop) {
            HStack(spacing: 8) {
                if case .countdown = model.phase {
                    Text("Cancel")
                } else {
                    Circle().fill(.white).frame(width: 11, height: 11)
                    Text(recordTitle)
                    Text(CaptureKeys.shared.shortcut(.record)?.label ?? "").font(.system(size: 11, weight: .semibold).monospaced())
                }
            }
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
        }
        .buttonStyle(HUDButtonStyle(fill: canRecord ? Brand.record : .white.opacity(0.12)))
        .disabled(!canRecord)
        .accessibilityLabel(model.phase == .idle ? recordTitle : "Cancel countdown")
        .help(model.hasSource ? "\(recordTitle)\(CaptureKeys.shared.suffix(.record))"
                              : "Turn on the screen, camera, mic or computer sound first")
    }

    private var canRecord: Bool { model.hasSource || model.phase != .idle }

    private var optionsLabel: some View {
        Image(systemName: "slider.horizontal.3").font(.system(size: 15, weight: .medium))
            .frame(width: 38, height: HUDMetrics.control)
            .contentShape(.rect)
    }

    @ViewBuilder private var areaMenu: some View {
        Section("Whole source") {
            if NSScreen.screens.count > 1 {
                ForEach(NSScreen.screens, id: \.displayID) { screen in
                    Toggle("Whole Screen: \(screen.localizedName)",
                           isOn: Binding(get: { model.area == .display && model.chosenScreen.displayID == screen.displayID },
                                         set: { if $0 { model.displayID = screen.displayID; model.area = .display } }))
                }
                Button("Choose Display by Clicking…") { model.pickDisplay() }
            } else {
                Toggle("Whole Screen", isOn: Binding(get: { model.area == .display }, set: { if $0 { model.area = .display } }))
            }
            Toggle("Window", isOn: Binding(get: { model.area == .window }, set: { if $0 { model.area = .window } }))
        }
        Section("Region") {
            ForEach(CapturePreset.allCases) { preset in
                Toggle(preset.label, isOn: Binding(get: { model.area == .region && model.preset == preset },
                                                   set: { if $0 { model.area = .region; model.preset = preset } }))
            }
        }
    }

    @ViewBuilder private var optionsMenu: some View {
        Section("Capture") {
            Toggle("Countdown 3 s", isOn: $model.countdownEnabled)
            Toggle("Show cursor", isOn: $model.showCursor)
            Toggle("Log clicks", isOn: $model.logClicks)
            Toggle("Log shortcuts", isOn: $model.logShortcuts)
        }
        Section {
            Toggle("Record system audio", isOn: $model.systemAudio)
            Button("Recording Settings…") { openMediaSettings("recording") }
        }
        Section {
            Button("Show Recordings in Finder") {
                let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("demo it", isDirectory: true)
                try? FileManager.default.createDirectory(at: movies, withIntermediateDirectories: true)
                NSWorkspace.shared.open(movies)
            }
        }
    }

    // After Stop, if finishing the clips takes more than a moment.
    @ViewBuilder private var saving: some View {
        HUDDivider()
        HStack(spacing: 10) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(CaptureModel.savingText).font(.system(size: 14, weight: .semibold))
        }
        .padding(.horizontal, 12)
        .frame(height: HUDMetrics.control)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CaptureModel.savingText)
        .help("The editor opens when your clips are saved.")
    }

    // While recording or paused: timer, clip, new clip, sources, pause, stop.
    @ViewBuilder private var controls: some View {
        let paused = model.phase == .paused
        HUDDivider()
        HStack(spacing: 9) {
            // Recording is a pink dot; paused is two amber bars, so it isn't told by color alone.
            Group {
                if paused { Image(systemName: "pause.fill").font(.system(size: 12, weight: .bold)).foregroundStyle(.yellow) }
                else { Circle().fill(Brand.recordText).frame(width: 11, height: 11) }
            }
            .frame(width: 14)
            Text(clock(model.elapsed)).font(.system(size: 16, weight: .semibold).monospacedDigit())
            Text(paused ? "Paused" : model.narrating ? "\(model.cameraOnly ? "Take" : "Narration") \(model.clipCount)" : "Clip \(model.clipCount)")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 6)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(paused ? "Paused at \(clock(model.elapsed))" : "Recording, \(clock(model.elapsed))")
        Button(action: model.clipBreak) {
            Label("New Clip", systemImage: "scissors").font(.system(size: 13, weight: .medium)).padding(.horizontal, 10)
        }
        .buttonStyle(HUDButtonStyle())
        .disabled(model.phase != .recording)
        .opacity(model.phase == .recording ? 1 : 0.45)
        .accessibilityLabel(model.narrating ? "New narration clip" : "New clip")
        .help((model.narrating ? "Ends this narration clip and starts another" : "Ends this clip and starts another") + CaptureKeys.shared.suffix(.clipBreak))
        HUDDivider()
        SourceButtons(model: model)
        HUDDivider()
        Button(action: model.pauseOrResume) {
            Label(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 88)
        }
        .buttonStyle(HUDButtonStyle(fill: paused ? .accentColor : nil))
        .help((paused ? "Resume" : "Pause") + CaptureKeys.shared.suffix(.pause))
        Button(action: model.stop) {
            RoundedRectangle(cornerRadius: 3).fill(.white).frame(width: 14, height: 14).frame(width: 50)
        }
        .buttonStyle(HUDButtonStyle(fill: Brand.record))
        .disabled(model.phase == .finishing || model.phase == .starting)
        .accessibilityLabel(model.narrating ? "Stop recording narration" : "Stop recording")
        .help("Stop\(CaptureKeys.shared.suffix(.record))")
    }

    private var recordTitle: String {
        if model.screenOn { return "Record" }
        if model.cameraName != nil { return "Record Camera" }
        if model.micName != nil { return "Record Narration" }
        return model.systemAudio ? "Record Sound" : "Record"
    }

    private var areaTitle: String {
        switch model.area {
        case .display: NSScreen.screens.count > 1 ? model.chosenScreen.localizedName : "Whole Screen"
        case .window: "Window"
        case .region: model.preset.label
        }
    }

    private func countdown(_ n: Int) -> some View {
        VStack(spacing: 6) {
            Text("\(n)").font(.system(size: 40, weight: .semibold).monospacedDigit())
                .frame(width: 84, height: 84)
                .hudGlass(Circle())
                .contentTransition(reduceMotion ? .opacity : .numericText(countsDown: true))
                .animation(.default, value: n)
            Text(CaptureKeys.shared.shortcut(.record).map { "\($0.label) cancels" } ?? "").font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 12).frame(height: 28).hudGlass(Capsule())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Recording starts in \(n)")
        .accessibilityAddTraits(.updatesFrequently)
    }

    /// Asks about a missing permission before recording starts. Nothing records until it's answered.
    private func gateCard(_ kind: Permissions.Kind) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: kind == .screen ? "exclamationmark.triangle.fill" : kind.symbol)
                    .foregroundStyle(kind == .screen ? .yellow : Brand.accentText).accessibilityHidden(true)
                Text(kind == .screen ? "demo it can't record the screen yet"
                     : kind == .microphone ? "Your microphone won't be recorded"
                     : kind == .camera ? "Your camera won't be recorded" : "Keyboard shortcuts won't be captured")
                    .font(.system(size: 13, weight: .semibold))
            }
            Text(kind == .screen
                 ? (Permissions.screenAskedBefore ? Permissions.staleHelp
                    : "Turn on \(Permissions.appName) under Screen & System Audio Recording, then relaunch it. Not in the list? Click + and choose \(Permissions.appName).")
                 : kind == .camera
                 ? (AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined
                    ? "macOS will ask whether demo it may use the camera."
                    : "Turn on demo it under Camera in Privacy & Security. The screen records either way.")
                 : kind == .microphone
                 ? (AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
                    ? "macOS will ask whether demo it may use the microphone."
                    : "Turn on demo it under Microphone in Privacy & Security. The screen records either way.")
                 : "Turn on demo it under Input Monitoring, then relaunch it. Not in the list? Click + and choose demo it. Clicks are recorded either way.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if kind == .input {
                Toggle("Don't ask again", isOn: $model.dontAskInput).font(.system(size: 12))
            }
            HStack(spacing: 8) {
                Button("Cancel", action: model.gateCancel).keyboardShortcut(.cancelAction)
                Button("Show in Finder") { Permissions.revealApp() }
                Spacer(minLength: 6)
                if kind == .screen {
                    if Permissions.screenAsked { Button("Relaunch") { Relaunch.now() }.help("macOS applies Screen Recording after \(Permissions.appName) starts again.") }
                    Button("Try Anyway", action: model.gateTryAnyway)
                } else if kind == .camera {
                    if !model.cameraOnly { Button("Record Without Camera", action: model.gateRecordWithoutCamera) }
                } else if kind == .microphone {
                    if !model.narrating || model.cameraOnly { Button("Record Without Mic", action: model.gateRecordWithoutMic) }
                } else {
                    Button("Record Without Shortcuts", action: model.gateRecordWithoutShortcuts)
                }
                Button(kind == .microphone && AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined ? "Allow Microphone"
                       : kind == .camera && AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined ? "Allow Camera" : "Open Settings",
                       action: model.gateOpenSettings)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 520)
        .hudGlass(RoundedRectangle(cornerRadius: 16))
        .hudDepth()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(kind.title) is off")
    }

    /// A small note about the mic, above the bar. It never stops the recording.
    private func micNote(_ note: MicNote) -> some View {
        HStack(spacing: 10) {
            Image(systemName: note.symbol).foregroundStyle(note == .muted ? Brand.recordText : .yellow).accessibilityHidden(true)
            Text(note.text).font(.system(size: 13))
            if note == .muted {
                Button("Unmute") { model.toggleMute() }.buttonStyle(.borderless)
            } else {
                Button("Microphone Settings…") { openMediaSettings("audio") }.buttonStyle(.borderless)
            }
            Button { model.micNote = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 14).frame(minHeight: 44)
        .hudGlass(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isStaticText)
        .onAppear { AccessibilityNotification.Announcement(note.text).post() }
    }

    private func notice(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow).accessibilityHidden(true)
            Text(text).font(.system(size: 13))
            if model.needsInputMonitoring && !model.needsPermission {
                Button("Open Settings", action: model.openInputMonitoringSettings).buttonStyle(.borderless)
            }
            if model.needsPermission {
                Button("Open Settings", action: model.openPrivacySettings).buttonStyle(.borderless)
            }
            Button { model.message = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 14).frame(minHeight: 44)
        .hudGlass(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func clock(_ t: TimeInterval) -> String {
        let s = Int(t)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}


// MARK: - Bar depth

/// The capture bar has to stand out over anything on screen: busy, light or dark. A nearly solid plum body
/// (which also makes every point of it take the click) sits on Liquid Glass, so its edges still bend and light up
/// with what's behind, with a light rim and a dark hairline around it. With Reduce Transparency it's fully solid;
/// with Increase Contrast the edge is a clear line.
private struct HUDGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let high = contrast == .increased
        content
            // The glass is a layer of its own behind the controls. Glass recolors what it holds to suit what's
            // behind it, which turned the bar's icons black over a white page.
            .background {
                ZStack {
                    Color.clear.glassEffect(.regular, in: shape)
                    shape.inset(by: solid || high ? 0 : 1.5)
                        .fill(LinearGradient(colors: [Color(nsColor: Brand.rgb(0x2B1740)), Color(nsColor: Brand.rgb(0x1A0F26))], startPoint: .top, endPoint: .bottom))
                        .opacity(solid || high ? 1 : 0.92)
                }
            }
            .overlay {
                // Light catching the top edge.
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(high ? 1 : 0.6), .white.opacity(high ? 1 : 0.22)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: high ? 2 : 1)
                    .allowsHitTesting(false)
            }
            .overlay {
                // A dark hairline just outside, so the edge reads on white too.
                shape.inset(by: -0.75).strokeBorder(Color.black.opacity(high ? 1 : 0.6), lineWidth: high ? 1.5 : 0.75)
                    .allowsHitTesting(false)
            }
    }
}

/// A menu that opens from a bar button.
private struct BarMenu: ViewModifier {
    func body(content: Content) -> some View {
        content.menuStyle(.button).buttonStyle(HUDButtonStyle()).menuIndicator(.hidden).fixedSize()
    }
}

private struct HUDDepth: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        content
            .shadow(color: .black.opacity(0.45), radius: 1.5, y: 1)
            .shadow(color: .black.opacity(contrast == .increased ? 0.6 : 0.42), radius: 20, y: 12)
    }
}

extension View {
    func hudGlass<S: InsettableShape>(_ shape: S) -> some View { modifier(HUDGlass(shape: shape)) }
    func hudDepth() -> some View { modifier(HUDDepth()) }
}


enum MicNote: Hashable {
    case quiet, silent, clipping, muted
    var text: String {
        switch self {
        case .silent: "No sound is reaching the mic. Check it's the one you're speaking into: choose it from the arrow beside the mic."
        case .quiet: "Your mic sounds very quiet. Move closer, or raise its input volume."
        case .clipping: "Your mic is clipping. Lower its input volume, or move back a little."
        case .muted: "Your mic is muted. Click the mic to unmute."
        }
    }
    var symbol: String { self == .muted ? "mic.slash.fill" : "waveform.badge.exclamationmark" }
}

/// Opens Settings at one pane: "recording", "audio" or "video" (shown as Camera).
/// The capture bar is a panel that doesn't activate the app, so the app comes forward first, or
/// Settings would open behind whatever is in front. SwiftUI ignores the old showSettingsWindow: action,
/// so this goes through the openSettings action the app's commands hand over.
@MainActor func openMediaSettings(_ pane: String) {
    UserDefaults.standard.set(pane, forKey: "settings.tab")
    NSApp.activate()
    WindowOpener.shared.openSettings()
    // If that didn't bring a Settings window up, use the app menu's own Settings… item.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
        let shown = NSApp.windows.contains { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }
        guard !shown, let appMenu = NSApp.mainMenu?.items.first?.submenu,
              let item = appMenu.items.first(where: { $0.keyEquivalent == "," }),
              let index = appMenu.items.firstIndex(of: item) else { return }
        appMenu.performActionForItem(at: index)
    }
}

/// The capture bar's microphone control, a button of its own beside the bar. Its icon fills with the
/// live input level. Click mutes and unmutes (or, with no mic, turns on the default one); the arrow
/// opens the list of microphones.
struct MicButton: View {
    @ObservedObject var model: CaptureModel
    @ObservedObject var meter: MicMeter

    var body: some View {
        let name = model.micName
        HUDSplit(label: "Choose microphone", help: "Choose a microphone") {
            Button { model.toggleMic() } label: {
                VStack(spacing: 3) {
                    MicGlyph(level: meter.level, state: name == nil ? .off : model.micMuted ? .muted : .on)
                    if name != nil { MicDots(level: model.micMuted ? 0 : meter.level) }
                }
                .frame(width: 44)
            }
            .buttonStyle(HUDButtonStyle())
            .contextMenu { menu(name) }
            .accessibilityLabel("Microphone")
            .accessibilityValue(name.map { n in
                model.micMuted ? "\(n), muted" : "\(n), level \(MicGlyph.decibels(meter.level)), not muted"
            } ?? "None")
            .accessibilityHint(name == nil ? "Turns the microphone on" : model.isCapturing ? "Mutes or unmutes" : "Turns the microphone off")
            .accessibilityAction(named: "Choose Microphone") { openMediaSettings("audio") }
            .help((name.map { n in !model.isCapturing ? "\(n) is on. Click to turn the mic off."
                                 : model.micMuted ? "\(n) is muted. Click to unmute\(CaptureKeys.shared.suffix(.mute))."
                                                  : "\(n). Click to mute\(CaptureKeys.shared.suffix(.mute))." }
                   ?? "Mic off. Click to turn it on."))
        } items: {
            menu(name)
        }
    }

    @ViewBuilder private func menu(_ name: String?) -> some View {
        Picker("Microphone", selection: $model.micID) {
            Text("None").tag("")
            ForEach(AudioDevices.microphones, id: \.uniqueID) { device in
                Text(device.localizedName).tag(device.uniqueID)
            }
        }
        .pickerStyle(.inline)
        if name != nil {
            Button((model.micMuted ? "Unmute" : "Mute") + CaptureKeys.shared.shortcut(.mute).map { " (\($0.label))" }.orEmpty) { model.toggleMute() }
        }
        if name != nil && !Permissions.granted(.microphone) {
            Button("Allow Microphone…") { Permissions.openSettings(.microphone) }
        }
        Divider()
        Button("Microphone Settings…") { openMediaSettings("audio") }
    }
}

/// A mic symbol filled from the bottom by the input level: green, yellow when loud, red near full scale.
struct MicGlyph: View {
    enum State { case on, muted, off }
    let level: Float
    let state: State
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func decibels(_ level: Float) -> String {
        level < 0.001 ? "silent" : "\(Int((20 * log10(Double(level))).rounded())) dB"
    }

    var body: some View {
        let db = 20 * log10(max(0.0001, Double(level)))
        var fill = max(0, min(1, (db + 50) / 50))
        if reduceMotion { fill = (fill * 4).rounded() / 4 }
        let color: Color = db > -3 ? Brand.recordText : db > -12 ? .yellow : Brand.live
        return Group {
            switch state {
            case .on:
                ZStack {
                    Image(systemName: "mic")
                    Image(systemName: "mic.fill")
                        .foregroundStyle(color)
                        .mask(alignment: .bottom) {
                            GeometryReader { g in
                                // The stand is the lower third; the level rises through the capsule above it.
                                Rectangle().frame(height: fill <= 0.02 ? 0 : g.size.height * (0.36 + 0.64 * fill))
                                    .frame(maxHeight: .infinity, alignment: .bottom)
                            }
                        }
                        .animation(reduceMotion ? nil : .linear(duration: 0.08), value: fill)
                }
            case .muted:
                Image(systemName: "mic.slash.fill").foregroundStyle(Brand.recordText)
            case .off:
                Image(systemName: "mic.slash").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 16, weight: .medium))
        .frame(width: 28, height: 22)
        .accessibilityHidden(true)
    }
}

/// The input level as five dots under the mic, for a glance: how many are lit says how loud.
struct MicDots: View {
    let level: Float
    var body: some View {
        let db = 20 * log10(max(0.0001, Double(level)))
        let lit = db < -50 ? 0 : min(5, 1 + Int((db + 50) / 10))
        HStack(spacing: 3) {
            ForEach(0..<5, id: \.self) { i in
                Circle().fill(i < lit ? (i == 4 ? Color.yellow : Brand.live) : .white.opacity(0.25)).frame(width: 4, height: 4)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The bar's sources: screen, camera, mic, and the Mac's own sound. Before recording each turns on and off;
/// while recording only the mic can change (mute), so sources that are off are left out.
struct SourceButtons: View {
    @ObservedObject var model: CaptureModel

    var body: some View {
        HStack(spacing: 4) {
            if !model.isCapturing || model.screenOn {
                Button { model.toggleScreen() } label: {
                    SourceGlyph(symbol: "menubar.dock.rectangle", on: model.screenOn)
                }
                .buttonStyle(HUDButtonStyle())
                .disabled(model.isCapturing)
                .accessibilityLabel("Screen")
                .accessibilityValue(model.screenOn ? "on" : "off")
                .accessibilityAddTraits(.isToggle)
                .help(model.screenOn ? "Screen on. Click to record without it, over the edit from the playhead."
                                     : "Screen off. Click to record the screen too.")
            }
            if !model.isCapturing || model.cameraName != nil { CameraButton(model: model) }
            MicButton(model: model, meter: model.meter)
            if !model.isCapturing || model.systemAudio {
                Button { model.toggleSystemAudio() } label: {
                    SourceGlyph(symbol: "speaker.wave.2.fill", off: "speaker.slash", on: model.systemAudio)
                }
                .buttonStyle(HUDButtonStyle())
                .disabled(model.isCapturing)
                .accessibilityLabel("Computer sound")
                .accessibilityValue(model.systemAudio ? "on" : "off")
                .accessibilityAddTraits(.isToggle)
                .help(model.systemAudio ? "Computer sound on: apps and alerts are recorded, not demo it's own. Click to turn it off."
                                        : "Computer sound off. Click to record what the Mac plays.")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sources")
    }
}

/// A source's icon: full when on, dimmed with a slash when off.
struct SourceGlyph: View {
    let symbol: String
    var off: String?
    let on: Bool

    var body: some View {
        ZStack {
            Image(systemName: on ? symbol : (off ?? symbol))
                .foregroundStyle(on ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            if !on && off == nil {
                Rectangle().frame(width: 2, height: 26).rotationEffect(.degrees(-45)).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 16, weight: .medium))
        .frame(width: 44, height: 28)
        .accessibilityHidden(true)
    }
}

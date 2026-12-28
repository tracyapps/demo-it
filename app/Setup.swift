import AppKit
import AVFoundation
import IOKit.hid
import SwiftUI

/// The macOS permissions demo it uses, checked and asked for in one place.
@MainActor
enum Permissions {
    enum Kind: String, CaseIterable, Identifiable {
        case screen, microphone, camera, input
        var id: String { rawValue }
        var title: String {
            switch self {
            case .screen: "Screen Recording"
            case .microphone: "Microphone"
            case .camera: "Camera"
            case .input: "Input Monitoring"
            }
        }
        var settingsName: String {
            switch self {
            case .screen: "Screen & System Audio Recording"
            case .microphone: "Microphone"
            case .camera: "Camera"
            case .input: "Input Monitoring"
            }
        }
        /// macOS tells a running app about these at once, except Screen Recording, which it applies at the next launch.
        var needsRelaunch: Bool { self == .screen }
        var purpose: String {
            switch self {
            case .screen: "Needed to record. demo it records only the display or area you choose."
            case .microphone: "Optional. Records your voice with the screen, when you pick a microphone in the capture bar."
            case .camera: "Optional. Records your camera with the screen, as a presenter overlay. Choose it on the capture bar or in Settings › Video."
            case .input: "Optional. Shows keyboard shortcuts such as ⌘S as badges in your video."
            }
        }
        var required: Bool { self == .screen }
        var symbol: String {
            switch self {
            case .screen: "rectangle.dashed.badge.record"
            case .microphone: "mic"
            case .camera: "video"
            case .input: "keyboard"
            }
        }
        var pane: String {
            let base = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?"
            switch self {
            case .screen: return base + "Privacy_ScreenCapture"
            case .microphone: return base + "Privacy_Microphone"
            case .camera: return base + "Privacy_Camera"
            case .input: return base + "Privacy_ListenEvent"
            }
        }
    }

    static func granted(_ kind: Kind) -> Bool {
        switch kind {
        case .screen: CGPreflightScreenCaptureAccess()
        case .input: CGPreflightListenEventAccess()
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .camera: AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        }
    }

    /// Asks macOS, which also adds demo it to the list in System Settings so there's a switch to turn on.
    static func request(_ kind: Kind) {
        if kind == .screen {
            _ = screenAskedBefore   // Read before it's set, so it's what the last launch left.
            screenAsked = true
        }
        switch kind {
        case .microphone:
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        case .camera:
            AVCaptureDevice.requestAccess(for: .video) { _ in }
        case .screen:
            _ = CGRequestScreenCaptureAccess()
        case .input:
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            _ = CGRequestListenEventAccess()
            // Trying to listen also registers the app with Input Monitoring on some macOS versions.
            let callback: CGEventTapCallBack = { _, _, event, _ in Unmanaged.passUnretained(event) }
            if let probe = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                             eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
                                             callback: callback, userInfo: nil) {
                CFMachPortInvalidate(probe)
            }
        }
    }

    /// Asks, then opens the right page of Privacy & Security.
    static func openSettings(_ kind: Kind) {
        // The microphone asks in its own dialog the first time; Settings is only needed after a no.
        if (kind == .microphone && AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined)
            || (kind == .camera && AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined) {
            request(kind)
            return
        }
        request(kind)
        if let url = URL(string: kind.pane) { NSWorkspace.shared.open(url) }
    }

    /// For adding the app by hand with the + button in System Settings.
    static func revealApp() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    /// This app's name in System Settings. Testing builds have their own.
    static let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "demo it"

    /// Screen Recording was asked for, and still isn't allowed. Kept between launches: if it's off after a relaunch
    /// too, the switch may be on for another copy of the app, which macOS doesn't count.
    static var screenAsked: Bool {
        get { UserDefaults.standard.bool(forKey: "permissions.screenAsked") }
        set { UserDefaults.standard.set(newValue, forKey: "permissions.screenAsked") }
    }
    static let screenAskedBefore = screenAsked

    /// What to do when the switch is on in System Settings and macOS still says no.
    static var staleHelp: String {
        "Is \(appName) already on there? macOS may have saved that for another copy of it. Select \(appName) in the list, click the minus button to remove it, then click + and add it again. Turning the switch off and on isn’t enough. Then relaunch."
    }

    /// Whether the person said to record without shortcuts and not be asked again.
    static var skipInputPrompt: Bool {
        get { UserDefaults.standard.bool(forKey: "permissions.skipInput") }
        set { UserDefaults.standard.set(newValue, forKey: "permissions.skipInput") }
    }

    static var setupDone: Bool {
        get { UserDefaults.standard.bool(forKey: "setup.done") }
        set { UserDefaults.standard.set(newValue, forKey: "setup.done") }
    }
}

/// Quits, then opens the app again. A small helper waits for this copy to be gone before it opens the next, so there
/// are never two, and nothing opens if quitting is cancelled.
@MainActor
enum Relaunch {
    private static var helper: Process?

    static func now() {
        cancel()
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.1; done; exec /usr/bin/open \"$2\"",
                            "relaunch", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        do { try helper.run() } catch {
            failed()
            return
        }
        self.helper = helper
        AppDelegate.quitAnswer = nil
        // Comes back only if the app isn't quitting now.
        NSApp.terminate(nil)
        switch AppDelegate.quitAnswer {
        case .whenSaved: break   // It quits when the clips are saved, and the helper is still waiting.
        case .stay: cancel()
        case nil:
            cancel()
            failed()
        }
    }

    /// Quitting was called off, so nothing should open later.
    static func cancel() {
        helper?.terminate()
        helper = nil
    }

    private static func failed() {
        let alert = NSAlert()
        alert.messageText = "\(Permissions.appName) couldn’t relaunch"
        alert.informativeText = "Close any open dialogs, choose \(Permissions.appName) › Quit, then open it again from your Applications folder."
        alert.window.preventsApplicationTerminationWhenModal = false
        alert.runModal()
    }
}

/// Lets the app quit while this sheet is open. Otherwise macOS refuses with only a beep, whether it's Quit, an update
/// or "Quit & Reopen" in System Settings that asks. Nothing in demo it's sheets is lost by quitting.
private struct QuitsWithSheet: NSViewRepresentable {
    final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.preventsApplicationTerminationWhenModal = false
        }
    }
    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) { view.window?.preventsApplicationTerminationWhenModal = false }
}

extension View {
    /// Put this on the content of every sheet.
    func allowsQuitting() -> some View { background(QuitsWithSheet().accessibilityHidden(true)) }
}

extension NSSavePanel {
    /// `runModal`, but quitting isn't refused while the panel is open. Open panels are save panels too.
    func runAllowingQuit() -> NSApplication.ModalResponse {
        preventsApplicationTerminationWhenModal = false
        return runModal()
    }
}

/// Goes through what demo it needs from macOS before the first recording, and stays reachable from
/// the Welcome window and the demo it menu.
struct SetupView: View {
    let done: () -> Void
    @State private var status: [Permissions.Kind: Bool] = [:]
    /// Asked for since this launch.
    @State private var asked: Set<Permissions.Kind> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Set up demo it").font(.system(size: 22, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text("macOS asks you to allow these in Privacy & Security. This list updates by itself as you do. You can close it and come back from the demo it menu.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Permissions.Kind.allCases) { kind in row(kind) }
            VStack(alignment: .leading, spacing: 4) {
                Text("What's recorded").font(.system(size: 12, weight: .semibold))
                Text("Clicks, key presses made with ⌘, ⌃ or ⌥ (plus Return, Escape and Tab), and modifier keys held during a click. Plain typing is never recorded, and nothing is recorded while a password field is active. Sound only when you pick a microphone or turn on system audio. Everything stays on this Mac.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if offersRelaunch {
                    Button("Relaunch \(Permissions.appName)") { Relaunch.now() }
                        .help("macOS applies Screen Recording after the app starts again.")
                }
                Spacer()
                Button(allRequired ? "Done" : "Continue Later", action: close)
                    .keyboardShortcut(allRequired ? .defaultAction : .cancelAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .allowsQuitting()
        .onAppear(perform: refresh)
        .onExitCommand(perform: close)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onReceive(Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()) { _ in refresh() }
    }

    private var allRequired: Bool { Permissions.Kind.allCases.filter(\.required).allSatisfy { status[$0] == true } }

    private var offersRelaunch: Bool { asked.contains { $0.needsRelaunch && status[$0] != true } }

    private func close() {
        Permissions.setupDone = true
        done()
    }

    private func refresh() {
        for kind in Permissions.Kind.allCases {
            let on = Permissions.granted(kind)
            guard status[kind] != on else { continue }
            if status[kind] != nil {
                AccessibilityNotification.Announcement("\(kind.title) \(on ? "allowed" : "not allowed")").post()
            }
            status[kind] = on
        }
        if status[.screen] == true && Permissions.screenAsked { Permissions.screenAsked = false }
    }

    /// The next step for a permission that's been asked for and is still off.
    private func nextStep(_ kind: Permissions.Kind) -> String {
        guard kind == .screen else { return "Not in the list? Click + there and choose \(Permissions.appName)." }
        if Permissions.screenAskedBefore { return Permissions.staleHelp }
        return "Turned it on? Relaunch \(Permissions.appName) so macOS applies it. Not in the list? Click + there and choose \(Permissions.appName)."
    }

    @ViewBuilder private func row(_ kind: Permissions.Kind) -> some View {
        let on = status[kind] == true
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: kind.symbol).font(.system(size: 20)).foregroundStyle(Brand.accentText)
                .frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(kind.title).font(.system(size: 13, weight: .semibold))
                    Text(kind.required ? "Required" : "Optional").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text(kind.purpose).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !on && (asked.contains(kind) || kind == .screen && Permissions.screenAskedBefore) {
                    Text(nextStep(kind))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Show \(Permissions.appName) in Finder") { Permissions.revealApp() }
                        .buttonStyle(.link).font(.system(size: 11))
                }
            }
            Spacer(minLength: 8)
            if on {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).font(.system(size: 12, weight: .medium))
            } else {
                Button("Open Settings") {
                    asked.insert(kind)
                    Permissions.openSettings(kind)
                }
                .accessibilityLabel("Open Settings for \(kind.title)")
                .help("Asks macOS, then opens \(kind.settingsName) in System Settings.")
            }
        }
        .padding(12)
        .background(.primary.opacity(0.04), in: .rect(cornerRadius: 10))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(kind.title), \(kind.required ? "required" : "optional"), \(on ? "allowed" : "not allowed")")
    }
}

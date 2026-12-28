import AppKit
import SwiftUI

// Report a Bug and Suggest a Feature. Opens a filled-in GitHub issue in the browser; nothing is sent from the app.
// Private support tickets will replace the GitHub step once demo it has accounts.

enum FeedbackKind: String, CaseIterable, Identifiable {
    case bug, feature
    var id: String { rawValue }
    var title: String { self == .bug ? "Report a Bug" : "Suggest a Feature" }
    var prompt: String { self == .bug ? "What happened, and what did you do just before it?" : "What would you like to do, and how would it help?" }
    /// GitHub's own labels, which every new repository has.
    var label: String { self == .bug ? "bug" : "enhancement" }
}

@MainActor
final class FeedbackDraft: ObservableObject {
    static let shared = FeedbackDraft()
    @Published var kind = FeedbackKind.bug
    @Published var summary = ""
    @Published var detail = ""
    @Published var includeDetails = true
}

struct FeedbackReport {
    static let issues = "https://github.com/tracyapps/demo-it/issues/new"
    /// GitHub refuses very long links, so a longer report is copied for pasting instead.
    static let longestLink = 7000

    var kind: FeedbackKind
    var summary: String
    var detail: String
    var facts: [(name: String, value: String)]

    var body: String {
        var parts = [detail.trimmingCharacters(in: .whitespacesAndNewlines)]
        if !facts.isEmpty { parts.append("**About my setup**\n" + facts.map { "- \($0.name): \($0.value)" }.joined(separator: "\n")) }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    func link(body: String) -> URL? {
        var parts = URLComponents(string: Self.issues)
        parts?.queryItems = [.init(name: "labels", value: kind.label), .init(name: "title", value: summary), .init(name: "body", value: body)]
        // URLComponents leaves "+" alone, and GitHub would read it as a space.
        let query = parts?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        parts?.percentEncodedQuery = query
        return parts?.url
    }

    var isLong: Bool { (link(body: body)?.absoluteString.count ?? .max) > Self.longestLink }

    /// Facts that help find a problem: versions and counts, never names, words or pictures from the project.
    @MainActor static func facts(_ model: EditorModel) -> [(name: String, value: String)] {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?", build = info?["CFBundleVersion"] as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let chip = "Apple silicon"
        #else
        let chip = "Intel"
        #endif
        let edit = model.edit
        return [
            ("demo it", "\(version) (\(build))" + (Bundle.main.bundleIdentifier?.hasSuffix(".debug") == true ? ", testing build" : "")),
            ("macOS", "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion), \(chip)"),
            ("Open project", edit.clips.isEmpty ? "none"
             : "\(edit.clips.count) clips, \(edit.layers.count) overlays, \(edit.zooms.count) zooms, \(edit.texts.count) text, \(edit.captions.count) captions, \(edit.sounds.count) sounds"),
        ]
    }
}

struct FeedbackView: View {
    @ObservedObject var draft: FeedbackDraft
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focus: Field?
    @State private var copied = false
    private enum Field { case summary, detail }

    private var facts: [(name: String, value: String)] { FeedbackReport.facts(.shared) }
    private var report: FeedbackReport {
        .init(kind: draft.kind, summary: draft.summary.trimmingCharacters(in: .whitespacesAndNewlines), detail: draft.detail, facts: draft.includeDetails ? facts : [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("Kind of feedback", selection: $draft.kind) {
                ForEach(FeedbackKind.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            VStack(alignment: .leading, spacing: 6) {
                Text("Short summary").font(.system(size: 13, weight: .semibold)).accessibilityHidden(true)
                TextField("", text: $draft.summary)
                    .textFieldStyle(.roundedBorder).focused($focus, equals: .summary)
                    .accessibilityLabel("Short summary, needed")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(draft.kind.prompt).font(.system(size: 13, weight: .semibold)).accessibilityHidden(true)
                TextEditor(text: $draft.detail)
                    .font(.body).scrollContentBackground(.hidden).focused($focus, equals: .detail)
                    .padding(6).frame(height: 140)
                    .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(contrast == .increased ? 0.7 : 0.5)))
                    // Tab moves on to the next control rather than typing a tab.
                    .onKeyPress(.tab, phases: .down) { press in
                        guard press.modifiers.isEmpty || press.modifiers == .shift else { return .ignored }
                        if press.modifiers == .shift { NSApp.keyWindow?.selectPreviousKeyView(nil) } else { NSApp.keyWindow?.selectNextKeyView(nil) }
                        return .handled
                    }
                    .accessibilityLabel(draft.kind.prompt)
            }
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Include details about my setup", isOn: $draft.includeDetails)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(facts, id: \.name) { Text("\($0.name): \($0.value)") }
                }
                .font(.system(size: 12)).foregroundStyle(.secondary).padding(.leading, 20)
                .opacity(draft.includeDetails ? 1 : 0.5)
                .accessibilityElement(children: .combine)
            }
            Text("This opens GitHub in your browser, where you can check it before you post it. You need a free GitHub account, and anyone can read what you post. Your recordings and projects aren't included."
                 + (report.isLong ? " Your report is long, so it's copied for you to paste there." : ""))
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(copied ? "Copied" : "Copy Report") {
                    copy()
                    copied = true
                    AccessibilityNotification.Announcement("Report copied").post()
                }
                Spacer()
                Button("Cancel") { dismissWindow(id: "feedback") }.keyboardShortcut(.cancelAction)
                Button("Continue on GitHub") { open() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(report.summary.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(Brand.panel)
        .navigationTitle(draft.kind.title)
        .onAppear { focus = .summary }
        .onChange(of: draft.kind) { copied = false }
        .onChange(of: draft.summary) { copied = false }
        .onChange(of: draft.detail) { copied = false }
        .onChange(of: draft.includeDetails) { copied = false }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("\(report.summary)\n\n\(report.body)", forType: .string)
    }

    private func open() {
        let long = report.isLong
        if long { copy() }
        guard let url = report.link(body: long ? "(Paste your report here.)" : report.body), NSWorkspace.shared.open(url) else { return }
        // What was typed stays until the app quits, in case the page is closed before posting.
        dismissWindow(id: "feedback")
    }
}

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The first window: edit something you have, or record something new. Only one of the editor and the
/// capture bar opens from here, so the small bar never has to compete with the full editor.
struct WelcomeView: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow
    @State private var recordings: [URL] = []
    @State private var edits: [URL] = []
    @State private var shapes: [URL: CGSize] = [:]
    @State private var showSetup = false

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                BrandLogo(height: 96)
                    .padding(.leading, -3)
                    .accessibilityAddTraits(.isHeader)
                Text("Record a screen demo, then cut, frame and export it.")
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                choice(title: "Edit an existing video", detail: "Open a movie or a saved edit",
                       symbol: "film.stack", tint: Brand.accentText, key: "o", action: editExisting)
                choice(title: "Record a new video", detail: "Opens the capture bar",
                       symbol: "record.circle", tint: Brand.recordText, key: "r", action: recordNew)
            }
            if !recordings.isEmpty || !edits.isEmpty || !model.edit.clips.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recent").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    if !model.edit.clips.isEmpty {
                        recent(title: "Continue “\(model.title)”", detail: "\(model.edit.clips.count) clips, open now",
                               symbol: "arrow.uturn.forward", shape: model.edit.canvas.size, copy: { show(); model.startCopy() }) { show() }
                    }
                    ForEach(edits, id: \.self) { url in
                        recent(title: url.deletingPathExtension().lastPathComponent, detail: "Saved edit",
                               symbol: "doc", shape: shapes[url],
                               copy: { model.newProject(); model.openEdit(url) { model.startCopy() }; show() }) {
                            model.newProject(); model.openEdit(url); show()
                        }
                    }
                    ForEach(recordings, id: \.self) { folder in
                        let count = RecentProjects.movies(in: folder).count
                        recent(title: folder.lastPathComponent, detail: count == 1 ? "1 clip" : "\(count) clips",
                               symbol: "film", shape: shapes[folder]) { open(RecentProjects.movies(in: folder)) }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, alignment: .leading) {
            Button("Set Up Permissions…") { showSetup = true }
                .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Brand.accentText).underline()
                .padding(.horizontal, 28).padding(.bottom, 14)
                .help("Screen Recording and Input Monitoring: what demo it needs from macOS")
        }
        .padding(28)
        .frame(width: 560)
        .background(Brand.panel)
        .sheet(isPresented: $showSetup) { SetupView { showSetup = false } }
        .onReceive(NotificationCenter.default.publisher(for: .demoItShowSetup)) { _ in showSetup = true }
        // After the list is up, one at a time as they're read. A row whose file can't be read has no tag.
        .task(id: edits + recordings) {
            await withTaskGroup(of: (URL, CGSize?).self) { group in
                for url in edits { group.addTask { (url, await ShapeReader.project(url)) } }
                for folder in recordings {
                    guard let first = RecentProjects.movies(in: folder).first else { continue }
                    group.addTask { (folder, await ShapeReader.movie(first)?.size) }
                }
                for await (url, size) in group { if let size { shapes[url] = size } }
            }
        }
        .onAppear {
            // The first time, before anything is recorded, go through what macOS needs to allow.
            if !Permissions.setupDone { showSetup = true }
            recordings = RecentProjects.recordings
            edits = RecentProjects.edits
            WindowOpener.shared.closeWelcome = { dismissWindow(id: "welcome") }
        }
    }

    private func choice(title: String, detail: String, symbol: String, tint: Color, key: KeyEquivalent,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: symbol).font(.system(size: 26)).foregroundStyle(tint).frame(height: 32)
                    .accessibilityHidden(true)
                Text(title).font(.system(size: 15, weight: .semibold))
                Text("\(detail) · ⌘\(String(key.character).uppercased())").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .contentShape(.rect(cornerRadius: 16))
        }
        .buttonStyle(WelcomeCardStyle())
        .keyboardShortcut(key, modifiers: .command)
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }

    private func recent(title: String, detail: String, symbol: String, shape: CGSize? = nil, copy: (() -> Void)? = nil,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 18).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                // A column of its own, so the tags line up and nothing moves when they appear.
                Group { if let shape { ShapeTag(shape) } }.frame(width: 112, alignment: .leading)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(WelcomeRowStyle())
        .contextMenu { if let copy { Button("New Project from This One…", action: copy) } }
        .accessibilityLabel("\(title), \(detail)" + (shape.map { ", " + ShapeName($0).spoken } ?? ""))
    }

    private func show() {
        openWindow(id: "editor")
        dismissWindow(id: "welcome")
    }

    private func editExisting() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie] + ProjectFile.openable
        panel.allowsMultipleSelection = true
        panel.message = "Choose movies to edit, or a demo it project."
        let details = ImportDetails(project: nil)
        details.attach(to: panel)
        guard panel.runAllowingQuit() == .OK, !panel.urls.isEmpty else { return }
        if let edit = panel.urls.first(where: ProjectFile.isProject) {
            model.newProject()
            model.openEdit(edit)
            show()
        } else {
            open(panel.urls)
        }
    }

    private func open(_ movies: [URL]) {
        guard !movies.isEmpty else { return }
        model.newProject()
        model.add(movies)
        show()
    }

    private func recordNew() {
        model.newProject()
        dismissWindow(id: "welcome")
        CaptureCoordinator.shared.show()
    }
}

private struct WelcomeCardStyle: ButtonStyle {
    @Environment(\.colorSchemeContrast) private var contrast
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.focusEffect, .rect(cornerRadius: 16))
            .background(.primary.opacity(configuration.isPressed ? 0.1 : 0.05), in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(contrast == .increased ? 0.4 : 0.1)))
    }
}

private struct WelcomeRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(configuration.isPressed ? 0.08 : 0.0001), in: .rect(cornerRadius: 8))
    }
}


extension Notification.Name {
    /// Opens the setup sheet on the Welcome window.
    static let demoItShowSetup = Notification.Name("demoItShowSetup")
}

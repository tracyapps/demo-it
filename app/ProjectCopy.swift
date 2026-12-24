import AppKit
import SwiftUI

// New Project from This One: a copy of the open project in another shape, in its own file, using the same recordings.

extension EditorModel {
    /// Asks for the copy's name and shape.
    func startCopy() {
        guard !edit.hasNoContent else { return }
        // Clips still being recorded are for the open project.
        guard !CaptureCoordinator.shared.model.isCapturing else {
            status = "Finish recording before you make a new project from this one."
            return
        }
        player.pause()
        copyingProject = true
    }

    /// The shape people most likely want next: a wide project's vertical short, or a tall one's horizontal video.
    var copyShape: VideoShape { edit.canvas.aspect < 1 ? VideoShape(width: 1920, height: 1080) : .vertical }

    /// "Tour (Vertical)". A shape already in the name is replaced, and two shapes with the same word get their ratios.
    func copyName(for shape: VideoShape) -> String {
        guard shape != edit.canvas else { return "\(title) copy" }
        let base = title.replacing(#/ \((Vertical|Horizontal|Square)( [\d:]+)?\)$/#, with: "")
        return "\(base) (\(shape.name.word == edit.canvas.name.word ? shape.name.text : shape.name.word))"
    }

    /// Beside the open project's file, or where that file will go if it has none yet.
    var copyFolder: URL { fileURL?.deletingLastPathComponent() ?? Self.autosaveFolder }

    /// Saves this project, writes the copy to a new file, and opens it. Every id stays the same: links and groups
    /// inside the project depend on them, and nothing outside a project's own file is stored by id.
    func copyProject(named name: String, shape: VideoShape) {
        guard !edit.hasNoContent else { return }
        endCrop()
        player.pause()
        run {
            // Reshaping needs each picture's size. This also stops here, with nothing written, if a recording is missing.
            for file in Set(self.edit.clips.map(\.file) + self.edit.layers.map(\.file)) { _ = try await self.load(file) }
            guard self.saveIfNeeded() else { return }
            let folder = self.copyFolder
            var copy = self.edit
            let changed = copy.canvas != shape
            copy.name = name
            copy.reshape(to: shape) { self.sourceSize($0) }
            let url = try ProjectFile.create(Self.encoded(copy), named: name, in: folder)
            do { try await self.open(url) } catch {
                try? FileManager.default.removeItem(at: url)
                throw error
            }
            self.forgetUndo()
            self.fitPreview()
            self.status = changed ? "Zooms, text and captions may need a look in this new shape." : "This is the copy."
        }
    }
}

struct ProjectCopySheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var naming: Bool
    @State private var shape: VideoShape
    @State private var name: String
    /// The last name offered. The name follows the shape until someone types their own.
    @State private var offered: String

    init(model: EditorModel) {
        self.model = model
        let shape = model.copyShape, name = model.copyName(for: shape)
        _shape = State(initialValue: shape)
        _name = State(initialValue: name)
        _offered = State(initialValue: name)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let file = ProjectFile.free(trimmed, in: model.copyFolder)
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("New Project from This One").font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text("A copy with all your edits, using the same recordings. “\(model.title)” is saved and stays as it is.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Form {
                TextField("Name", text: $name).focused($naming)
                VideoShapePicker(model: model, selection: $shape)
            }
            Text("Saves as \(file.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))")
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    dismiss()
                    model.copyProject(named: trimmed, shape: shape)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 460)
        .onAppear { naming = true }
        .onChange(of: shape) {
            let next = model.copyName(for: shape)
            if name == offered { name = next }
            offered = next
        }
    }
}

/// In the File menu. Watches the project so it's off while there's nothing to copy.
struct ProjectCopyButton: View {
    @ObservedObject var model: EditorModel
    let openEditor: () -> Void

    var body: some View {
        Button("New Project from This One…") { openEditor(); model.startCopy() }
            .disabled(model.edit.hasNoContent)
    }
}

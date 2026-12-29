import SwiftUI

// Changing every piece of one recording together. Removing pauses cuts a camera take into many overlays; a new size,
// crop or shadow on one can go to the rest: once, with Apply to All, or as you change it, with Change All Together.

// MARK: - What a look is made of

/// One setting of how a piece looks, which can be copied on its own so pieces placed differently keep the rest.
struct LookPart<Item> {
    let differs: (Item, Item) -> Bool
    let copy: (Item, inout Item) -> Void

    init<V: Equatable>(_ path: WritableKeyPath<Item, V>) {
        differs = { $0[keyPath: path] != $1[keyPath: path] }
        copy = { $1[keyPath: path] = $0[keyPath: path] }
    }
}

/// A piece of a recording whose look can be shared with the others.
protocol Piece: Identifiable where ID == UUID {
    var file: URL { get }
    static var parts: [LookPart<Self>] { get }
}

extension Piece {
    /// The settings, by place in `parts`, in which two pieces differ.
    static func changes(_ a: Self, _ b: Self) -> Set<Int> { Set(parts.indices.filter { parts[$0].differs(a, b) }) }
}

extension LayerClip: Piece {
    static let parts: [LookPart<LayerClip>] = [
        .init(\.box.origin.x), .init(\.box.origin.y), .init(\.box.size.width), .init(\.box.size.height), .init(\.rotation),
        .init(\.crop.fill), .init(\.crop.scale), .init(\.crop.x), .init(\.crop.y),
        .init(\.mask), .init(\.cornerRadius), .init(\.feather), .init(\.borderWidth), .init(\.borderColor),
        .init(\.shadow.on), .init(\.shadow.color), .init(\.shadow.opacity), .init(\.shadow.blur), .init(\.shadow.x), .init(\.shadow.y),
        .init(\.backdrop), .init(\.effects), .init(\.effectsBypassed),
    ]
    func looksLike(_ other: LayerClip) -> Bool { Self.changes(self, other).isEmpty }
}

extension Clip: Piece {
    /// Its placement, with the default one spelled out so its numbers can be compared.
    var placed: ClipPlacement {
        get { placement ?? .filled }
        set { placement = newValue == .filled ? nil : newValue }
    }
    static let parts: [LookPart<Clip>] = [
        .init(\.placed.scale), .init(\.placed.x), .init(\.placed.y), .init(\.effects), .init(\.effectsBypassed),
    ]
}

/// The other pieces of a selected one's recording.
struct PieceSet: Equatable {
    /// What the setting is saved under: the recording session's folder, or the one file.
    let key: String
    let ids: [UUID]
    let camera: Bool, main: Bool
    /// "camera clips", "screen clips", "clips".
    var noun: String { camera ? "Camera Clips" : main ? "Screen Clips" : "Overlay Clips" }
}

/// A change to one piece that the others don't have yet.
struct LookChange: Equatable {
    let id: UUID
    var parts: Set<Int>
}

extension Edit {
    private static let keys = KeyCache()
    private final class KeyCache: @unchecked Sendable {
        private let lock = NSLock()
        private var made: [URL: (String, Bool)] = [:]
        func key(_ file: URL) -> (key: String, camera: Bool) {
            lock.withLock {
                if let k = made[file] { return k }
                let camera = CameraTake.isTake(file)
                // Clips recorded in one session are in one folder, named by the app: "Clip 02", "Clip 02 Camera".
                let session = file.deletingPathExtension().lastPathComponent.range(of: #"^Clip \d+( Camera)?$"#, options: .regularExpression) != nil
                let k = (session ? file.deletingLastPathComponent().path + (camera ? "#camera" : "#screen") : file.path, camera)
                made[file] = k
                return k
            }
        }
    }

    static func pieceKey(_ file: URL, main: Bool) -> (key: String, camera: Bool) {
        let k = keys.key(file)
        return ((main ? "main:" : "overlay:") + k.key, k.camera)
    }

    /// The pieces that belong with an item, itself included. Nil when it's the only one.
    func pieces(of item: EditorModel.Selection?) -> PieceSet? {
        switch item {
        case .layer(let id):
            guard let file = layers.first(where: { $0.id == id })?.file else { return nil }
            let k = Self.pieceKey(file, main: false)
            let ids = layers.filter { Self.pieceKey($0.file, main: false).key == k.key }.map(\.id)
            return ids.count > 1 ? PieceSet(key: k.key, ids: ids, camera: k.camera, main: false) : nil
        case .clip(let id):
            guard let file = clips.first(where: { $0.id == id })?.file else { return nil }
            let k = Self.pieceKey(file, main: true)
            let ids = clips.filter { Self.pieceKey($0.file, main: true).key == k.key }.map(\.id)
            return ids.count > 1 ? PieceSet(key: k.key, ids: ids, camera: false, main: true) : nil
        default: return nil
        }
    }

    /// Whether pieces change together: as chosen, or, when nobody has, on for those that removing pauses or fillers
    /// made, while they all still look the same.
    func changesTogether(_ set: PieceSet) -> Bool {
        if let chosen = together[set.key] { return chosen }
        guard autoCut ?? true else { return false }
        let ids = Set(set.ids)
        if set.main {
            let mine = clips.filter { ids.contains($0.id) }
            guard let first = mine.first, mine.allSatisfy({ Clip.changes($0, first).isEmpty }) else { return false }
            return zip(clips, clips.dropFirst()).filter { ids.contains($0.id) && $0.file == $1.file && $1.first > $0.end }.count >= (autoCut == nil ? 3 : 1)
        }
        let mine = layers.filter { ids.contains($0.id) }.sorted { $0.start < $1.start }
        guard let first = mine.first, mine.allSatisfy({ $0.looksLike(first) }) else { return false }
        // Pieces that meet end to end with some of the recording gone from between them.
        return zip(mine, mine.dropFirst()).filter { $0.file == $1.file && $0.stop == $1.start && $1.first > $0.end }.count >= (autoCut == nil ? 3 : 1)
    }
}

// MARK: - Sharing changes

extension EditorModel {
    var selectedPieces: PieceSet? { edit.pieces(of: selection) }

    private var selectedID: UUID? {
        switch selection { case .layer(let id), .clip(let id): id; default: nil }
    }

    /// Called after every change to the edit: gives what changed on one piece to the rest when they change together,
    /// and otherwise remembers it for Apply to All.
    func shareLooks(from old: Edit) {
        // Another shape of video changes every piece in its own way.
        guard old.canvas == edit.canvas else { lookChange = nil; return }
        var layers = edit.layers, clips = edit.clips
        let a = share(&layers, old: old.layers, was: old, main: false)
        let b = share(&clips, old: old.clips, was: old, main: true)
        if a { edit.layers = layers }
        if b { edit.clips = clips }
    }

    private func share<P: Piece>(_ items: inout [P], old: [P], was: Edit, main: Bool) -> Bool {
        guard items.count > 1, !old.isEmpty else { return false }
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var changed: [Int: Set<Int>] = [:]
        for i in items.indices {
            guard let b = before[items[i].id] else { continue }
            let c = P.changes(b, items[i])
            if !c.isEmpty { changed[i] = c }
        }
        guard !changed.isEmpty else { return false }
        var wrote = false
        for (key, mine) in Dictionary(grouping: changed.keys, by: { Edit.pieceKey(items[$0].file, main: main).key }) {
            // The one being worked on leads. Every other piece that changed at the same time keeps its own change.
            let lead = mine.first { items[$0].id == selectedID } ?? mine.min()!
            let parts = changed[lead]!, id = items[lead].id
            guard let set = was.pieces(of: main ? .clip(id) : .layer(id)) else { continue }
            guard was.changesTogether(set), onlyThis != id else {
                if mine.count == 1 {
                    lookChange = lookChange?.id == id ? LookChange(id: id, parts: lookChange!.parts.union(parts)) : LookChange(id: id, parts: parts)
                }
                // Set apart on purpose, the rest still go on changing together.
                if onlyThis == id, was.together[key] == nil { edit.together[key] = true }
                continue
            }
            let from = items[lead]
            for i in items.indices where i != lead && Edit.pieceKey(items[i].file, main: main).key == key && before[items[i].id] != nil {
                let own = changed[i] ?? []
                for p in parts where !own.contains(p) { P.parts[p].copy(from, &items[i]) }
                items[i] = fitted(items[i])
            }
            if edit.together[key] == nil { edit.together[key] = true }
            lookChange = nil
            wrote = true
        }
        return wrote
    }

    /// A look copied from a recording of another shape, kept within this one's own limits.
    private func fitted<P: Piece>(_ item: P) -> P {
        if var layer = item as? LayerClip { layer.crop = limited(layer.crop, for: layer); return layer as! P }
        if var clip = item as? Clip, let p = clip.placement, let source = sourceSize(clip.file) {
            let next = p.settled(source: source, canvas: edit.canvas)
            clip.placement = next.isFilled(source: source, canvas: edit.canvas) ? nil : next
            return clip as! P
        }
        return item
    }

    /// The other pieces that would change if the selected one's last change, or its whole look, went to them all.
    func piecesToChange(everything: Bool) -> Int {
        guard let set = selectedPieces, let id = selectedID else { return 0 }
        func count<P: Piece>(_ items: [P]) -> Int {
            guard let from = items.first(where: { $0.id == id }) else { return 0 }
            let parts = everything ? Set(P.parts.indices) : lookChange?.id == id ? lookChange!.parts : []
            return items.filter { $0.id != id && set.ids.contains($0.id) && !P.changes(from, $0).isDisjoint(with: parts) }.count
        }
        return set.main ? count(edit.clips) : count(edit.layers)
    }

    /// Gives the selected piece's last change, or its whole look, to the others of its recording. One undo step.
    func applyToAllPieces(everything: Bool = false) {
        guard !inactive(.video) else { noteInactive(.video); return }
        guard let set = selectedPieces, let id = selectedID else { return }
        let n = piecesToChange(everything: everything)
        guard n > 0 else { status = "They already match."; return }
        let last = lookChange?.id == id ? lookChange!.parts : []
        func apply<P: Piece>(_ items: [P]) -> [P] {
            guard let from = items.first(where: { $0.id == id }) else { return items }
            return items.map { item in
                guard item.id != id, set.ids.contains(item.id) else { return item }
                var next = item
                for p in everything ? Set(P.parts.indices) : last { P.parts[p].copy(from, &next) }
                return fitted(next)
            }
        }
        sharing = false
        if set.main { let next = apply(edit.clips); change { $0.clips = next } } else { let next = apply(edit.layers); change { $0.layers = next } }
        sharing = true
        lookChange = nil
        status = "Changed \(n) other \(n == 1 ? String(set.noun.lowercased().dropLast()) : set.noun.lowercased())."
    }

    /// Turns Change All Together on or off for the selected piece's recording. Kept in the project.
    func setTogether(_ on: Bool) {
        guard let set = selectedPieces else { return }
        onlyThis = nil
        guard edit.changesTogether(set) != on || edit.together[set.key] == nil else { return }
        change { $0.together[set.key] = on }
        AccessibilityNotification.Announcement(on ? "Changes now go to all \(set.ids.count) \(set.noun.lowercased())" : "Changes now go to one clip at a time").post()
    }

    /// The selected piece changes alone until another is picked.
    func setOnlyThis(_ on: Bool) {
        onlyThis = on ? selectedID : nil
        AccessibilityNotification.Announcement(on ? "Changing only this clip" : "Changing all together").post()
    }
}

// MARK: - Controls

/// Over the preview while a piece is selected: what a change reaches, and the way to change that.
struct TogetherBar: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        if let set = model.selectedPieces {
            let alone = model.onlyThis != nil
            if model.edit.changesTogether(set) {
                HStack(spacing: 10) {
                    Image(systemName: alone ? "square" : "square.stack.3d.up.fill").accessibilityHidden(true)
                    Text(alone ? "Changing only this clip" : "Changing all \(set.ids.count) \(set.noun.lowercased())")
                        .font(.system(size: 12, weight: .medium)).fixedSize()
                    Button(alone ? "Change All" : "Only This One") { model.setOnlyThis(!alone) }
                        .controlSize(.small)
                        .help(alone ? "Go back to changing them together" : "Changes this clip on its own until you pick another")
                }
            } else {
                let n = model.piecesToChange(everything: false)
                if n > 0 {
                    HStack(spacing: 10) {
                        Image(systemName: "square.stack.3d.up").accessibilityHidden(true)
                        Button("Apply to \(n) Other \(n == 1 ? String(set.noun.dropLast()) : set.noun)") { model.applyToAllPieces() }
                            .controlSize(.small)
                            .help("Gives them what you just changed here, and nothing else")
                        Button { model.lookChange = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(.borderless).controlSize(.small)
                            .accessibilityLabel("Dismiss")
                    }
                }
            }
        }
    }

    /// Whether there's anything to show.
    static func shows(_ model: EditorModel) -> Bool {
        guard let set = model.selectedPieces, !model.inactive(.video) else { return false }
        return model.edit.changesTogether(set) || model.piecesToChange(everything: false) > 0
    }
}

/// The same, at the top of a piece's inspector.
struct TogetherSection: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        if let set = model.selectedPieces {
            let on = model.edit.changesTogether(set), n = model.piecesToChange(everything: false)
            InspectorSection("\(set.ids.count) \(set.noun)") {
                Toggle("Change all together", isOn: Binding(get: { on }, set: { model.setTogether($0) }))
                    .toggleStyle(.switch).controlSize(.small)
                    .disabled(model.locked.contains(.video))
                    .help("Size, position, crop, mask, border, shadow, rotation and effects go to every clip as you change them")
                if on {
                    Toggle("Only this one for now", isOn: Binding(get: { model.onlyThis != nil }, set: { model.setOnlyThis($0) }))
                        .toggleStyle(.checkbox)
                        .disabled(model.locked.contains(.video))
                } else {
                    Button(n > 0 ? "Apply Change to \(n) Other\(n == 1 ? "" : "s")" : "Apply Change to All") { model.applyToAllPieces() }
                        .disabled(n == 0 || model.locked.contains(.video))
                        .help("Gives the others what you just changed here, and nothing else")
                }
                Text(on ? "What you change here changes in all of them. Settings you leave alone stay as they are in each."
                        : "Changes stay on this clip until you apply them.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The same commands, for the Clip menu and a clip's own menu.
struct TogetherMenu: View {
    @ObservedObject var model: EditorModel
    /// The clip the menu was opened on; nil uses the selected one.
    var item: EditorModel.Selection?

    var body: some View {
        let set = model.edit.pieces(of: item ?? model.selection)
        let here = item == nil || item == model.selection
        let n = here ? model.piecesToChange(everything: false) : 0
        Menu("Change All \(set?.noun ?? "Clips")") {
            Toggle("Change All Together", isOn: Binding(get: { set.map { model.edit.changesTogether($0) } ?? false },
                                                       set: { on in pick(); model.setTogether(on) }))
            Divider()
            Button(n > 0 ? "Apply Last Change to \(n) Other\(n == 1 ? "" : "s")" : "Apply Last Change to All") { model.applyToAllPieces() }
                .disabled(n == 0)
            Button("Make All Look Like This One") { pick(); model.applyToAllPieces(everything: true) }
        }
        .disabled(set == nil || model.locked.contains(.video))
    }

    private func pick() { if let item, item != model.selection { model.setSelection(item, extra: []) } }
}

import Foundation

@MainActor private func cutUp(auto: Bool) async throws -> EditorModel {
    let m = try await Fixture.shared().model()
    m.rippleCut([(40, 50), (90, 100), (140, 150), (200, 220)], what: "test", auto: auto)
    return m
}

@MainActor let togetherTests: [(String, () async throws -> Void)] = [
    ("together: on after removing pauses", {
        let m = try await cutUp(auto: true)
        let id = m.edit.layers[2].id
        m.setSelection(.layer(id), extra: [])
        check(m.selectedPieces?.ids.count == 5, "\(m.selectedPieces?.ids.count ?? 0) pieces")
        check(m.edit.changesTogether(m.selectedPieces!), "on by itself")
        m.setLayerBox(2, CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.4))
        check(m.edit.layers.allSatisfy { $0.box == m.edit.layers[2].box && $0.crop == m.edit.layers[2].crop }, "all moved")
        checkSync(m.edit)
        m.change { $0.layers[2].shadow.blur = 33; $0.layers[2].effects = [] ; $0.layers[2].rotation = 12 }
        check(m.edit.layers.allSatisfy { $0.shadow.blur == 33 && $0.rotation == 12 }, "all styled")
        m.undo()
        check(m.edit.layers.allSatisfy { $0.rotation == 0 }, "one undo")
        m.undo()
        check(m.edit.layers.allSatisfy { $0.box.minX == 0.7 }, "and the move in one")
        m.redo()
        check(m.edit.layers.allSatisfy { $0.box.minX == 0.1 }, "redo")
        let saved = try JSONDecoder().decode(Edit.self, from: JSONEncoder().encode(m.edit))
        check(saved.together == m.edit.together && saved.autoCut == true, "kept in the project")
    }),
    ("together: only this one", {
        let m = try await cutUp(auto: true)
        m.setSelection(.layer(m.edit.layers[1].id), extra: [])
        m.setOnlyThis(true)
        m.change { $0.layers[1].box.origin.x = 0.05 }
        check(m.edit.layers.filter { $0.box.minX == 0.05 }.count == 1, "just the one")
        m.setSelection(.layer(m.edit.layers[3].id), extra: [])
        check(m.onlyThis == nil, "ends with the selection")
        m.change { $0.layers[3].cornerRadius = 40 }
        check(m.edit.layers.allSatisfy { $0.cornerRadius == 40 }, "together again")
        check(m.edit.layers[1].box.minX == 0.05, "and the odd one keeps its place")
    }),
    ("together: off after cutting by hand", {
        let m = try await cutUp(auto: false)
        m.setSelection(.layer(m.edit.layers[0].id), extra: [])
        check(!m.edit.changesTogether(m.selectedPieces!), "off")
        m.change { $0.layers[4].box.origin.y = 0.2 }
        m.change { $0.layers[0].box.size.width = 0.5 }
        m.change { $0.layers[0].borderWidth = 6 }
        check(m.edit.layers.filter { $0.borderWidth == 6 }.count == 1, "one")
        check(m.piecesToChange(everything: false) == 4, "\(m.piecesToChange(everything: false)) to change")
        m.applyToAllPieces()
        check(m.edit.layers.allSatisfy { $0.borderWidth == 6 && $0.box.width == 0.5 }, "both changes to all")
        check(m.edit.layers[4].box.minY == 0.2, "only what changed")
        check(m.piecesToChange(everything: false) == 0, "nothing left to apply")
        m.undo()
        check(m.edit.layers.filter { $0.borderWidth == 6 }.count == 1, "one undo step")
        m.setTogether(true)
        m.change { $0.layers[0].feather = 9 }
        check(m.edit.layers.allSatisfy { $0.feather == 9 }, "switched on")
    }),
    ("together: main clips", {
        let m = try await cutUp(auto: true)
        for _ in 0..<100 where m.sourceSize(m.edit.clips[0].file) == nil { try await Task.sleep(for: .milliseconds(20)) }
        m.setSelection(.clip(m.edit.clips[1].id), extra: [])
        check(m.selectedPieces?.main == true && m.edit.changesTogether(m.selectedPieces!), "on")
        m.change { $0.clips[1].placement = ClipPlacement(scale: 0.6, x: 0.6, y: 0.5) }
        check(m.edit.clips.allSatisfy { $0.placement?.scale == 0.6 }, "\(m.edit.clips.map { $0.placement?.scale ?? 1 })")
    }),
    ("together: cutting doesn't count as a change", {
        let m = try await cutUp(auto: false)
        m.setSelection(.layer(m.edit.layers[0].id), extra: [])
        m.rippleCut([(10, 20)], what: "test")
        check(m.lookChange == nil && m.edit.together.isEmpty, "nothing noted")
    }),
]

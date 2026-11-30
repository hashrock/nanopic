import Foundation

/// 複数のレイヤーを選んでいるときの、まとめての操作（取り消しは 1 回で全部戻る）
extension Editor {
    /// 描画系の操作（移動・変形・色調補正・消去）の対象になる、描けるラスターレイヤーを下から順に。
    /// 編集レイヤーと選択中のレイヤーのうち、ロック・非表示のものは除く。
    /// expandFolders なら、選んだフォルダーの中のレイヤーも対象にする
    public func editableTargetLayerIDs(expandFolders: Bool = true) -> [UUID] {
        guard !isPosed else { return [] }
        var out: [UUID] = []
        func add(_ n: LayerNode) {
            if n.kind == .raster {
                if !n.locked && doc.isEffectivelyVisible(n.id) { out.append(n.id) }
            } else if expandFolders && !n.locked {
                for c in n.children { add(c) }
            }
        }
        for id in targetLayerIDs { doc.node(id).map(add) }
        return out
    }

    /// 移動・変形・色調補正できるレイヤーがあるか
    public var canEditTargetLayers: Bool { !editableTargetLayerIDs().isEmpty }

    /// 複数のレイヤーを選んでいるか（編集レイヤーのほかにも選んでいる）
    public var hasMultipleLayerSelection: Bool { !selectedLayerIDs.isEmpty }

    /// 操作対象のレイヤー（編集レイヤー＋選択中）すべての属性を変える（不透明度・合成モード・ロックなど）。
    /// coalesce なら、続けて変えたもの（スライダーのドラッグ）を 1 つの操作にまとめる
    public func setTargetLayersProperty(label: String, coalesce: Bool = false, _ body: (inout LayerNode) -> Void) {
        let ids = targetLayerIDs
        guard !ids.isEmpty else { return }
        if ids.count == 1 {
            setLayerProperty(ids[0], label: label, coalesce: coalesce, body)
            return
        }
        let key = ids.map(\.uuidString).sorted().joined(separator: ",")
        checkpoint(label, coalesceKey: coalesce ? "prop-\(label)-\(key)" : nil)
        for id in ids { doc.modify(id, body) }
        structureChanged()
    }
}

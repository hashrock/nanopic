import CoreGraphics
import Foundation

extension Editor {
    /// その点に見えている画素を持つ、いちばん上のレイヤー（CLIP STUDIO の「レイヤー選択」。⌘⇧+クリック）。
    /// 閉じたフォルダーの中も見る。見えていないレイヤー・ほぼ透明な画素は飛ばす
    public func layer(atPixel p: CGPoint, minAlpha: Float = 0.1) -> UUID? {
        let x = Int(p.x.rounded(.down)), y = Int(p.y.rounded(.down))
        guard doc.bounds.contains(x, y) else { return nil }
        var found: UUID?
        func visit(_ nodes: [LayerNode], parentOpacity: Float) {
            for n in nodes.reversed() where found == nil && n.visible {
                let op = parentOpacity * n.opacity
                if n.isFolder {
                    visit(n.children, parentOpacity: op)
                } else if n.tiles.contentBounds()?.contains(x, y) == true {
                    let a = Float(n.tiles.pixel(x, y).3) / 255
                    if a * op >= minAlpha { found = n.id }
                }
            }
        }
        visit(doc.layers, parentOpacity: 1)
        return found
    }

    // MARK: - オブジェクト選択（今は文字レイヤーだけ）

    /// 文字レイヤーを動かし始める（ドラッグの開始）。動かした量は moveObject に、始めの位置からの差で渡す
    public func beginObjectMove(_ id: UUID) -> Bool {
        guard let t = doc.node(id)?.text, doc.node(id)?.locked == false else { return false }
        objectMoveStart = (id, t.origin, false)
        return true
    }

    /// ドラッグ中に呼ぶ。始めの位置からの差（キャンバスの px）
    public func moveObject(by d: CGPoint) {
        guard var s = objectMoveStart, var t = doc.node(s.id)?.text else { return }
        if !s.recorded {
            // 実際に動かしたときだけ取り消しの履歴に残す
            checkpoint(L("文字レイヤーの移動"))
            s.recorded = true
            objectMoveStart = s
        }
        let before = doc.node(s.id)?.tiles.contentBounds() ?? .zero
        t.origin = CGPoint(x: (s.origin.x + d.x).rounded(), y: (s.origin.y + d.y).rounded())
        let tiles = textTiles(t)
        doc.modify(s.id) {
            $0.text = t
            $0.tiles = tiles
        }
        contentChanged(s.id, rect: before.union(tiles.contentBounds() ?? .zero), keepsText: true)
    }

    public func endObjectMove() {
        objectMoveStart = nil
    }

    /// 文字レイヤーを矢印キーなどで少し動かす（続けて押したら取り消しは 1 回分）
    public func nudgeText(_ id: UUID, by d: CGPoint) {
        guard var t = doc.node(id)?.text, doc.node(id)?.locked == false else { return }
        t.x += d.x
        t.y += d.y
        setText(t, layerID: id, coalesceKey: "nudge-\(id)")
    }
}

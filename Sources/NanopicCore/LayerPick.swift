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
}

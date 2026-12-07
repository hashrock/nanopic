import CoreGraphics
import Foundation

// 文字レイヤー（docs/text-layers.md）。文字の中身（TextContent）を持つ画素のレイヤーで、画素は中身から作り直す。
// ブラシ・塗りつぶし・変形（平行移動以外）などで画素に手を入れると、ただの画素のレイヤーに戻る（ラスタライズ。取り消せる）
extension Editor {
    /// 文字の中身から画素を作る（キャンバスの外は捨てる）
    func textTiles(_ content: TextContent) -> TileMap {
        let (mask, bounds) = TextRasterizer.mask(content)
        var tiles = TileMap()
        let r = bounds.intersection(doc.bounds)
        guard !r.isEmpty else { return tiles }
        let c = content.color
        let w = bounds.width
        for key in r.tileKeys {
            let t = tiles.mutableTile(key, gen: gen)
            let tr = key.rect.intersection(r)
            for y in tr.minY..<tr.maxY {
                for x in tr.minX..<tr.maxX {
                    let m = mask[(y - bounds.minY) * w + (x - bounds.minX)]
                    if m == 0 { continue }
                    let a = Float(m) / 255
                    let o = t.pixels + ((y - key.y * kTileSize) * kTileSize + (x - key.x * kTileSize)) * 4
                    o[0] = Compositor.toByte(c.x * a); o[1] = Compositor.toByte(c.y * a)
                    o[2] = Compositor.toByte(c.z * a); o[3] = m
                }
            }
        }
        tiles.pruneTransparent(r.tileKeys)
        return tiles
    }

    /// 文字の中身の見本の画像（入力中に重ねて見せる。縦書きの入力中など）。範囲はキャンバス座標
    public static func textPreviewImage(_ content: TextContent) -> (image: CGImage, bounds: IntRect)? {
        let (mask, bounds) = TextRasterizer.mask(content)
        guard !bounds.isEmpty else { return nil }
        let c = content.color
        var rgba = [UInt8](repeating: 0, count: bounds.width * bounds.height * 4)
        for i in 0..<mask.count where mask[i] != 0 {
            let a = Float(mask[i]) / 255
            rgba[i * 4] = Compositor.toByte(c.x * a); rgba[i * 4 + 1] = Compositor.toByte(c.y * a)
            rgba[i * 4 + 2] = Compositor.toByte(c.z * a); rgba[i * 4 + 3] = mask[i]
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let img = CGImage(width: bounds.width, height: bounds.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                bytesPerRow: bounds.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return (img, bounds)
    }

    /// 文字レイヤーを消す（文字ツールで中身を空にして確定したとき）
    public func deleteTextLayer(_ id: UUID) {
        guard doc.node(id)?.text != nil else { return }
        setActiveLayer(id)
        deleteSelectedLayers()
    }

    /// 編集レイヤーの上に文字レイヤーを足す（取り消しは 1 回分）。足したレイヤーの ID。空の文字なら足さない
    @discardableResult
    public func addTextLayer(_ content: TextContent) -> UUID? {
        commitTransform()
        guard !content.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        checkpoint(L("文字入れ"))
        var node = LayerNode(name: content.layerName)
        node.text = content
        node.tiles = textTiles(content)
        let (parent, index) = insertionPoint()
        doc.insert(node, parentPath: parent, index: index)
        doc.activeLayerID = node.id
        selectedLayerIDs = []
        structureChanged()
        return node.id
    }

    /// 文字レイヤーの中身を変える（取り消しは 1 回分）。名前が文字の頭のままなら、名前も合わせる
    /// coalesceKey を渡すと、同じキーで続けて変えたものを取り消し 1 回分にまとめる（スライダーを動かしている間など）
    public func setText(_ content: TextContent, layerID: UUID, coalesceKey: String? = nil) {
        commitTransform()
        guard let node = doc.node(layerID), let old = node.text, old != content else { return }
        checkpoint(L("文字の編集"), coalesceKey: coalesceKey)
        let before = node.tiles.contentBounds() ?? .zero
        let tiles = textTiles(content)
        let renamed = node.name == old.layerName
        doc.modify(layerID) {
            $0.text = content
            $0.tiles = tiles
            if renamed { $0.name = content.layerName }
        }
        if renamed { structureChanged() }
        contentChanged(layerID, rect: before.union(tiles.contentBounds() ?? .zero), keepsText: true)
    }

    /// 文字レイヤーをただの画素のレイヤーにする（取り消しは 1 回分）
    public func rasterizeText(_ layerID: UUID) {
        guard doc.node(layerID)?.text != nil else { return }
        commitTransform()
        checkpoint(L("文字をラスタライズ"))
        doc.modify(layerID) { $0.text = nil }
        revision += 1
    }

    /// その点にある、いちばん上の見えている文字レイヤー（文字の画素の範囲で当たりをとる。少し余白をつける）
    public func textLayer(at p: CGPoint, margin: Int = 4) -> UUID? {
        var found: UUID?
        func visit(_ nodes: [LayerNode]) {
            // 上のレイヤーから見る
            for n in nodes.reversed() where found == nil && n.visible {
                if n.isFolder {
                    visit(n.children)
                } else if n.text != nil, !n.locked, let b = n.tiles.contentBounds() {
                    let r = IntRect(x: b.minX - margin, y: b.minY - margin, width: b.width + margin * 2, height: b.height + margin * 2)
                    if r.contains(Int(p.x.rounded(.down)), Int(p.y.rounded(.down))) { found = n.id }
                }
            }
        }
        visit(doc.layers)
        return found
    }

    /// 平行移動だけの変形を確定するとき、文字レイヤーは基準点を動かして描き直す（画素を動かすとぼやけ、ラスタライズにもなるので）。
    /// 描き直したら true
    func moveTextLayer(_ id: UUID, by d: CGPoint) -> Bool {
        guard var content = doc.node(id)?.text else { return false }
        content.x += d.x
        content.y += d.y
        let tiles = textTiles(content)
        doc.modify(id) {
            $0.text = content
            $0.tiles = tiles
        }
        return true
    }
}

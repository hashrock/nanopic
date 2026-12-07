import CoreGraphics
import Metal
import MetalKit
import NanopicCore
import QuartzCore

private let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float4 m0;   // a, b, c, d  (canvas → view の線形部分)
    float4 m1;   // tx, ty, viewW, viewH
    float4 m2;   // かたまりの範囲（キャンバス座標）x, y, w, h
    float4 m3;   // uvW, uvH, checkerSize(px), unused
};

struct VOut {
    float4 position [[position]];
    float2 uv;
};

vertex VOut vmain(uint vid [[vertex_id]], constant Uniforms& u [[buffer(0)]]) {
    float2 corners[4] = { float2(0, 0), float2(1, 0), float2(0, 1), float2(1, 1) };
    float2 uv = corners[vid];
    float2 c = u.m2.xy + uv * u.m2.zw;
    float2 v = float2(u.m0.x * c.x + u.m0.z * c.y + u.m1.x,
                      u.m0.y * c.x + u.m0.w * c.y + u.m1.y);
    VOut o;
    o.position = float4(v.x / u.m1.z * 2.0 - 1.0, 1.0 - v.y / u.m1.w * 2.0, 0, 1);
    o.uv = uv * u.m3.xy;
    return o;
}

fragment float4 fmain(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]],
                      sampler smp [[sampler(0)]], constant Uniforms& u [[buffer(0)]]) {
    float4 c = tex.sample(smp, in.uv);
    float2 p = floor(in.position.xy / u.m3.z);
    float k = fmod(p.x + p.y, 2.0) < 0.5 ? 1.0 : 0.82;
    return float4(c.rgb + float3(k) * (1.0 - c.a), 1.0);
}
"""

/// レンダラーが表示に使う情報（Mac・iPad のキャンバスがそれぞれ実装する）
public protocol CanvasRenderHost: AnyObject {
    var editor: Editor { get }
    /// 再生中（オニオンスキンを出さない）
    var isPlaybackActive: Bool { get }
    /// キャンバスの外の灰色（0...1）
    var backgroundGray: Double { get }
    /// キャンバス座標 → ビュー座標（ポイント）
    var canvasToView: CGAffineTransform { get }
    var zoom: CGFloat { get }
    /// 1 ポイントあたりのピクセル数
    var displayScale: CGFloat { get }
}

/// 1 フレームの時間の内訳（ミリ秒）
public struct RenderTiming: Sendable {
    public var start: Double
    public var dirtyWidth: Int
    public var dirtyHeight: Int
    public var compositeMs: Double
    public var waitMs: Double
    public var uploadMs: Double
    public var drawableMs: Double
    public var totalMs: Double
    public var gpuMs: Double
}

struct RenderUniforms {
    var m0: SIMD4<Float>
    var m1: SIMD4<Float>
    var m2: SIMD4<Float>
    var m3: SIMD4<Float>
}

/// 表示のかたまり 1 つ（512×512 のミップマップつきテクスチャ）
private final class DisplayChunk {
    let key: DisplayChunkKey
    let texture: MTLTexture
    var lastUsed = 0
    var needsMipmaps = false

    init(key: DisplayChunkKey, texture: MTLTexture) {
        self.key = key
        self.texture = texture
    }
}

/// 合成結果を、見えている所だけ・倍率に合った細かさのかたまり（DisplayTiling）で持ち、変わった所だけ合成し直して表示する。
/// 原稿全体を見るための粗い段はいつも持ち、細かい段がまだできていない所はそれで埋める（600dpi の原稿でもメモリは画面の大きさで決まる）
public final class MetalRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    let linearSampler: MTLSamplerState
    let nearestSampler: MTLSamplerState
    private var chunks: [DisplayChunkKey: DisplayChunk] = [:]
    private var docSize = (0, 0)
    private var frameNumber = 0
    /// 合成の一時バッファ（片 1 つ分。2048×2048）
    private var pieceBuffer: UnsafeMutablePointer<UInt8>?
    private let pieceSize = 2048
    private var lastCommand: MTLCommandBuffer?
    private var waitedThisFrame = false
    private var lastOnionVersion = -1
    private var lastPlaybackKey: String?
    public weak var canvas: CanvasRenderHost?
    /// 設定するとフレームごとの時間の内訳をメインスレッドで受け取れる（性能計測用）
    public var onTiming: ((RenderTiming) -> Void)?

    /// 今持っている表示のテクスチャのおおよそのバイト数（確かめる用）
    public var textureBytes: Int { chunks.count * DisplayTiling.chunkSize * DisplayTiling.chunkSize * 4 * 4 / 3 }

    public init?(view: MTKView) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        do {
            let lib = try device.makeLibrary(source: shaderSource, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = lib.makeFunction(name: "vmain")
            desc.fragmentFunction = lib.makeFunction(name: "fmain")
            desc.colorAttachments[0].pixelFormat = view.colorPixelFormat
            pipeline = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            print("Metal pipeline error: \(error)")
            return nil
        }
        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear
        sd.magFilter = .linear
        sd.mipFilter = .linear
        // かたまりの継ぎ目が透けないよう、端は端の画素を伸ばす
        sd.sAddressMode = .clampToEdge
        sd.tAddressMode = .clampToEdge
        linearSampler = device.makeSamplerState(descriptor: sd)!
        sd.magFilter = .nearest
        nearestSampler = device.makeSamplerState(descriptor: sd)!
        super.init()
        view.device = device
    }

    deinit {
        pieceBuffer?.deallocate()
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    private func makeChunk(_ key: DisplayChunkKey) -> DisplayChunk? {
        let n = DisplayTiling.chunkSize
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: n, height: n, mipmapped: true)
        desc.usage = [.shaderRead]
        #if os(macOS)
        desc.storageMode = device.hasUnifiedMemory ? .shared : .managed
        #else
        desc.storageMode = .shared
        #endif
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        let c = DisplayChunk(key: key, texture: tex)
        chunks[key] = c
        return c
    }

    /// 前のフレームの GPU の読み出しが終わってから書き換える（フレームに 1 回だけ待つ）
    private func waitForGPU() -> Double {
        if waitedThisFrame { return 0 }
        waitedThisFrame = true
        let t = CACurrentMediaTime()
        lastCommand?.waitUntilCompleted()
        return (CACurrentMediaTime() - t) * 1000
    }

    /// 表示の絵の出どころ（ふつうは合成。再生中はキャッシュした絵。オニオンスキンを重ねる）
    private struct Source {
        let doc: DocumentState
        let options: CompositeOptions
        let playback: [UInt8]?
        let onion: [UInt8]?
    }

    /// region（キャンバス座標）を合成し直して、targets のかたまりに書く
    private func refresh(_ region: IntRect, targets: [DisplayChunk], source: Source, timing: inout RenderTiming) {
        let doc = source.doc
        let clipped = region.intersection(doc.bounds)
        guard !clipped.isEmpty, !targets.isEmpty else { return }
        let maxLevel = targets.map(\.key.level).max() ?? 0
        let aligned = DisplayTiling.align(clipped, level: maxLevel)
        if pieceBuffer == nil { pieceBuffer = .allocate(capacity: pieceSize * pieceSize * 4) }
        guard let buf = pieceBuffer else { return }
        let w = doc.width
        for piece in DisplayTiling.pieces(aligned, size: pieceSize) {
            let ts = targets.filter { !$0.key.canvasRect.intersection(piece).isEmpty }
            if ts.isEmpty { continue }
            let t0 = CACurrentMediaTime()
            buf.update(repeating: 0, count: piece.width * piece.height * 4)
            let inside = piece.intersection(doc.bounds)
            if let image = source.playback {
                image.withUnsafeBufferPointer { p in
                    for y in inside.minY..<inside.maxY {
                        (buf + ((y - piece.minY) * piece.width + (inside.minX - piece.minX)) * 4)
                            .update(from: p.baseAddress! + (y * w + inside.minX) * 4, count: inside.width * 4)
                    }
                }
            } else {
                Compositor.composite(doc, rect: piece, options: source.options, into: buf, bufferWidth: piece.width,
                                     bufferOrigin: (piece.minX, piece.minY))
            }
            if let onion = source.onion {
                Self.blendOver(onion, docWidth: w, rect: inside, into: buf, piece: piece)
            }
            timing.compositeMs += (CACurrentMediaTime() - t0) * 1000
            timing.waitMs += waitForGPU()
            let t1 = CACurrentMediaTime()
            for c in ts {
                let origin = c.key.canvasRect
                if c.key.level == 0 {
                    let r = piece.intersection(origin)
                    c.texture.replace(region: MTLRegionMake2D(r.minX - origin.minX, r.minY - origin.minY, r.width, r.height),
                                      mipmapLevel: 0,
                                      withBytes: buf + ((r.minY - piece.minY) * piece.width + (r.minX - piece.minX)) * 4,
                                      bytesPerRow: piece.width * 4)
                } else if let d = DisplayTiling.downsample(UnsafePointer(buf), region: piece, into: c.key) {
                    let n = DisplayTiling.chunkSize
                    let tr = d.texels.intersection(IntRect(x: 0, y: 0, width: n, height: n))
                    if tr.isEmpty { continue }
                    d.pixels.withUnsafeBytes { p in
                        c.texture.replace(region: MTLRegionMake2D(tr.minX, tr.minY, tr.width, tr.height), mipmapLevel: 0,
                                          withBytes: p.baseAddress!, bytesPerRow: d.texels.width * 4)
                    }
                }
                c.needsMipmaps = true
            }
            timing.uploadMs += (CACurrentMediaTime() - t1) * 1000
        }
    }

    /// premultiplied の over 合成（rect の中だけ）。top は原稿全体の大きさ、dst は片の大きさ
    private static func blendOver(_ top: [UInt8], docWidth w: Int, rect: IntRect, into dst: UnsafeMutablePointer<UInt8>, piece: IntRect) {
        guard top.count >= w * (rect.maxY) * 4 else { return }
        top.withUnsafeBufferPointer { src in
            let s = src.baseAddress!
            for y in rect.minY..<rect.maxY {
                for x in rect.minX..<rect.maxX {
                    let so = (y * w + x) * 4
                    let a = Int(s[so + 3])
                    if a == 0 { continue }
                    let k = 255 - a
                    let d = dst + ((y - piece.minY) * piece.width + (x - piece.minX)) * 4
                    for c in 0..<4 { d[c] = UInt8(min(255, Int(s[so + c]) + (Int(d[c]) * k + 127) / 255)) }
                }
            }
        }
    }

    private func requestAnotherFrame(_ view: MTKView) {
        DispatchQueue.main.async { [weak view] in
            #if os(macOS)
            view?.needsDisplay = true
            #else
            view?.setNeedsDisplay()
            #endif
        }
    }

    public func draw(in view: MTKView) {
        guard let canvas else { return }
        let frameStart = CACurrentMediaTime()
        var timing = RenderTiming(start: frameStart, dirtyWidth: 0, dirtyHeight: 0, compositeMs: 0, waitMs: 0,
                                  uploadMs: 0, drawableMs: 0, totalMs: 0, gpuMs: 0)
        frameNumber += 1
        waitedThisFrame = false
        let editor = canvas.editor
        // ポーズ中はデフォーマをかけた絵を出す
        let doc = editor.displayDoc
        let w = doc.width, h = doc.height
        var dirty = editor.takeDirtyRect()
        if docSize != (w, h) {
            chunks.removeAll()
            docSize = (w, h)
            dirty = .zero
        }
        // 再生中は、コマごとにキャッシュした絵をそのまま出す（合成もオニオンスキンもしない）
        let playbackFrame = editor.playbackImage().flatMap { $0.image.count == w * h * 4 ? $0 : nil }
        if let frame = playbackFrame {
            if frame.key != lastPlaybackKey {
                lastPlaybackKey = frame.key
                dirty = doc.bounds
            }
        } else if lastPlaybackKey != nil {
            // 再生を止めたら合成し直す
            lastPlaybackKey = nil
            dirty = doc.bounds
        }
        // オニオンスキン（再生中は出さない）。作り直したら全体を描き直す
        let onion = canvas.isPlaybackActive ? nil : editor.onionSkinImage()
        let onionVersion = onion == nil ? -1 : editor.onionSkinVersion
        if playbackFrame == nil, onionVersion != lastOnionVersion {
            dirty = doc.bounds
            lastOnionVersion = onionVersion
        }
        let source = Source(doc: doc, options: editor.compositeOptions(), playback: playbackFrame?.image,
                            onion: playbackFrame == nil ? onion.flatMap { $0.count == w * h * 4 ? $0 : nil } : nil)

        // どの段のどのかたまりが要るか
        let overview = DisplayTiling.overviewLevel(width: w, height: h)
        let scale = Double(canvas.zoom * canvas.displayScale)
        let level = DisplayTiling.level(canvasPixelsPerScreenPixel: scale > 0 ? 1 / scale : 1, overview: overview)
        let visibleRect = DisplayTiling.visibleCanvasRect(viewSize: view.bounds.size, canvasToView: canvas.canvasToView)
        let overviewKeys = DisplayTiling.keys(level: overview, covering: doc.bounds, docWidth: w, docHeight: h)
        var detailKeys = level < overview ? DisplayTiling.keys(level: level, covering: visibleRect, docWidth: w, docHeight: h) : []
        // 画面の真ん中に近い所から作る
        let cx = visibleRect.minX + visibleRect.width / 2, cy = visibleRect.minY + visibleRect.height / 2
        func distance(_ k: DisplayChunkKey) -> Int {
            let r = k.canvasRect
            let dx = r.minX + r.width / 2 - cx, dy = r.minY + r.height / 2 - cy
            return dx * dx + dy * dy
        }
        detailKeys.sort { distance($0) < distance($1) }
        let wanted = Set(overviewKeys + detailKeys)

        // 変わった所: 今要らないかたまりは捨て、要るものは合成し直す
        if !dirty.isEmpty {
            timing.dirtyWidth = dirty.width
            timing.dirtyHeight = dirty.height
            for (k, _) in chunks where !wanted.contains(k) && !k.canvasRect.intersection(dirty).isEmpty {
                chunks[k] = nil
            }
            let targets = chunks.values.filter { !$0.key.canvasRect.intersection(dirty).isEmpty }
            refresh(dirty, targets: targets, source: source, timing: &timing)
        }

        // まだないかたまりを作る（全体の段を先に。1 フレームに使う時間を決め、残りは次のフレームで）
        let budgetEnd = frameStart + 0.012
        var made = 0
        var remaining = false
        for k in overviewKeys + detailKeys where chunks[k] == nil {
            if made > 0, CACurrentMediaTime() > budgetEnd {
                remaining = true
                break
            }
            guard let c = makeChunk(k) else { continue }
            refresh(k.canvasRect, targets: [c], source: source, timing: &timing)
            made += 1
        }
        if remaining { requestAnotherFrame(view) }

        // 持ちすぎたら、しばらく使っていないものから捨てる
        let limit = wanted.count + 48
        if chunks.count > limit {
            let old = chunks.values.filter { !wanted.contains($0.key) }.sorted { $0.lastUsed < $1.lastUsed }
            for c in old.prefix(chunks.count - limit) { chunks[c.key] = nil }
        }

        let drawableStart = CACurrentMediaTime()
        guard let rpd = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cmd = queue.makeCommandBuffer() else { return }
        timing.drawableMs = (CACurrentMediaTime() - drawableStart) * 1000
        let needMips = chunks.values.filter(\.needsMipmaps)
        if !needMips.isEmpty, let blit = cmd.makeBlitCommandEncoder() {
            for c in needMips {
                blit.generateMipmaps(for: c.texture)
                c.needsMipmaps = false
            }
            blit.endEncoding()
        }
        let bg = canvas.backgroundGray
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: bg, green: bg, blue: bg, alpha: 1)
        rpd.colorAttachments[0].loadAction = .clear
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) else { return }
        let t = canvas.canvasToView
        let vs = view.bounds.size
        let checker = 8 * Float(canvas.displayScale)
        enc.setRenderPipelineState(pipeline)
        // 全体の段を下に敷き、細かい段をその上に描く（どれも不透明に描くので重ねても混ざらない）
        let drawList = overviewKeys.compactMap { chunks[$0] } + detailKeys.compactMap { chunks[$0] }
        for c in drawList {
            c.lastUsed = frameNumber
            let full = c.key.canvasRect
            let r = full.intersection(doc.bounds)
            if r.isEmpty { continue }
            var u = RenderUniforms(
                m0: SIMD4(Float(t.a), Float(t.b), Float(t.c), Float(t.d)),
                m1: SIMD4(Float(t.tx), Float(t.ty), Float(vs.width), Float(vs.height)),
                m2: SIMD4(Float(r.minX), Float(r.minY), Float(r.width), Float(r.height)),
                m3: SIMD4(Float(r.width) / Float(full.width), Float(r.height) / Float(full.height), checker, 0))
            enc.setVertexBytes(&u, length: MemoryLayout<RenderUniforms>.stride, index: 0)
            enc.setFragmentBytes(&u, length: MemoryLayout<RenderUniforms>.stride, index: 0)
            enc.setFragmentTexture(c.texture, index: 0)
            // 拡大表示ではピクセルをくっきり見せる
            enc.setFragmentSamplerState(c.key.level == 0 && canvas.zoom >= 2 ? nearestSampler : linearSampler, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        enc.endEncoding()
        cmd.present(drawable)
        if onTiming != nil {
            timing.totalMs = (CACurrentMediaTime() - frameStart) * 1000
            let finished = timing
            cmd.addCompletedHandler { [weak self] c in
                var t = finished
                t.gpuMs = (c.gpuEndTime - c.gpuStartTime) * 1000
                DispatchQueue.main.async { self?.onTiming?(t) }
            }
        }
        cmd.commit()
        lastCommand = cmd
    }
}

import CoreGraphics
import Foundation
import Observation

/// 作品パッケージ（`作品.npic`）。アニメ・リグ・複数ページを使う作品の形（docs/npic.md）。
/// 絵を描くだけなら素の PSD で、動き（タイムライン・リグ）や 2 ページ目を持つ書類はこの形で保存する。
///
/// ```
/// 作品.npic/
///   book.json        ← 版番号、ページの順
///   pages/
///     <id>.psd       ← 1 ページ = 1 PSD。ファイル名はページの ID（並べ替えで改名しない）
///     <id>.json      ← そのページのタイムライン・リグ・書き出し設定（なければ置かない）
///   thumbs/
///     <id>.png       ← ページ一覧のサムネイル（長辺 256px）。なくても開ける
/// ```
///
/// パッケージは選んだ書類そのものなので、App Sandbox の中でも iPadOS でも、中身を全部読み書きできる
/// （サイドカーのような関連ファイルの仕組みは要らない）。読み書きは WorkBook を通す。
public enum Work {
    public static let pathExtension = "npic"
    /// Info.plist の UTExportedTypeDeclarations で宣言する型（com.apple.package に準拠）
    public static let typeIdentifier = "com.hashrock.nanopic.work"
    public static let currentVersion = 1

    static let manifestName = "book.json"
    static let pagesFolder = "pages"
    static let thumbsFolder = "thumbs"
    /// サムネイルの長辺
    public static let thumbnailSize = 256

    /// book.json
    public struct Manifest: Codable, Equatable, Sendable {
        public var version = Work.currentVersion
        public var pages: [Page] = []

        public init() {}

        private enum CodingKeys: String, CodingKey { case version, pages }

        /// 知らない項目や足りない項目があっても読めるようにする
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Work.currentVersion
            pages = try c.decodeIfPresent([Page].self, forKey: .pages) ?? []
        }
    }

    public struct Page: Codable, Equatable, Sendable {
        public var id: UUID
        public init(id: UUID) { self.id = id }
    }

    /// pages/<id>.json: ページの動きと書き出し設定
    public struct PageInfo: Codable, Equatable, Sendable {
        public var timeline: Timeline?
        public var rig: Rig?
        public var publish: PublishSettings?

        public init(timeline: Timeline? = nil, rig: Rig? = nil, publish: PublishSettings? = nil) {
            self.timeline = timeline
            self.rig = rig
            self.publish = publish
        }

        public var isEmpty: Bool { (timeline?.isEmpty ?? true) && (rig?.isEmpty ?? true) && publish == nil }

        private enum CodingKeys: String, CodingKey { case timeline, rig, publish }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            timeline = try c.decodeIfPresent(Timeline.self, forKey: .timeline)
            rig = try c.decodeIfPresent(Rig.self, forKey: .rig)
            publish = try c.decodeIfPresent(PublishSettings.self, forKey: .publish)
        }
    }

    public enum WorkError: LocalizedError {
        case noPages
        case newerVersion(Int)

        public var errorDescription: String? {
            switch self {
            case .noPages: L("作品にページがありません")
            case .newerVersion: L("新しい版の Nanopic で作った作品です。Nanopic を新しくしてから開いてください")
            }
        }
    }

    static func pageURL(_ work: URL, _ id: UUID, _ ext: String) -> URL {
        work.appendingPathComponent(pagesFolder).appendingPathComponent(id.uuidString).appendingPathExtension(ext)
    }

    static func thumbURL(_ work: URL, _ id: UUID) -> URL {
        work.appendingPathComponent(thumbsFolder).appendingPathComponent(id.uuidString).appendingPathExtension("png")
    }

    static let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return enc
    }()
}

/// 作品 1 つ（ページの列）。ページ 1 枚に Editor 1 つで、開いたページだけを読み込む。
/// ページを並べ替えても、ファイル名（ページの ID）は変えない。
@Observable
public final class WorkBook {
    /// ページの順
    public private(set) var pageIDs: [UUID]
    /// 保存してある作品の場所。読み込んでいないページはここから読み、保存のときもここからコピーする
    public private(set) var url: URL?
    /// url の作品に入っているページ
    @ObservationIgnored private var onDisk: Set<UUID> = []
    private var editors: [UUID: Editor] = [:]
    /// ページの追加・削除・並べ替えをしてから保存していない
    public private(set) var structureChanged = false

    /// 1 ページの作品にする（PSD や新しい書類から）。保存するまでファイルはない
    public init(editor: Editor) {
        let id = editor.workPageID ?? UUID()
        editor.workPageID = id
        pageIDs = [id]
        editors[id] = editor
    }

    /// 開く。最初のページだけ読み込む
    public init(contentsOf url: URL) throws {
        let manifest = try JSONDecoder().decode(Work.Manifest.self,
                                                from: Data(contentsOf: url.appendingPathComponent(Work.manifestName)))
        if manifest.version > Work.currentVersion { throw Work.WorkError.newerVersion(manifest.version) }
        guard !manifest.pages.isEmpty else { throw Work.WorkError.noPages }
        pageIDs = manifest.pages.map(\.id)
        self.url = url
        onDisk = Set(pageIDs)
        _ = try editor(pageIDs[0])
    }

    /// 保存していない変更がある（どれかのページ、またはページの構成）。まだ作品として保存していなければいつも true
    /// （保存済みの PSD から作った作品も、.npic を書くまでは保存が要る。iPad の自動保存もこれを見る）
    public var isDirty: Bool { url == nil || structureChanged || editors.values.contains { $0.isDirty } }

    /// 読み込んであるページの Editor
    public func loadedEditor(_ id: UUID) -> Editor? { editors[id] }

    /// 保存してある作品の中のサムネイル（読み込んでいないページの一覧に使う）。なければ nil
    public func savedThumbnailURL(_ id: UUID) -> URL? {
        guard let url, onDisk.contains(id) else { return nil }
        let t = Work.thumbURL(url, id)
        return FileManager.default.fileExists(atPath: t.path) ? t : nil
    }

    /// ページの Editor。読み込んでいなければ作品から読む
    public func editor(_ id: UUID) throws -> Editor {
        if let e = editors[id] { return e }
        guard pageIDs.contains(id), let url, onDisk.contains(id) else { throw Work.WorkError.noPages }
        let doc = try PSD.read(Data(contentsOf: Work.pageURL(url, id, "psd")))
        var sidecar = Sidecar()
        // ページの動きが読めなくても絵は開く（次に保存するとき書き直す）
        if let data = try? Data(contentsOf: Work.pageURL(url, id, "json")),
           let info = try? JSONDecoder().decode(Work.PageInfo.self, from: data) {
            sidecar.timeline = info.timeline
            sidecar.rig = info.rig
            sidecar.publish = info.publish
        }
        let e = Editor(width: 1, height: 1)
        e.load(doc, url: url, sidecar: sidecar, workPageID: id)
        editors[id] = e
        return e
    }

    /// 保存してあって変更のないページを手放す（メモリを空ける）。変更があれば手放さない
    @discardableResult
    public func unload(_ id: UUID) -> Bool {
        guard let e = editors[id], !e.isDirty, onDisk.contains(id) else { return false }
        editors[id] = nil
        return true
    }

    /// 白紙のページを after の次（nil なら最後）に足す
    @discardableResult
    public func addPage(after: UUID?, width: Int, height: Int) -> UUID {
        let e = Editor(width: width, height: height)
        return insert(e, after: after)
    }

    /// ページを複製して、元のページの次に置く
    @discardableResult
    public func duplicatePage(_ id: UUID) throws -> UUID {
        let src = try editor(id)
        src.commitTransform()
        src.prepareForSave()
        let e = Editor(width: 1, height: 1)
        e.load(src.doc, url: nil, sidecar: src.sidecar)
        return insert(e, after: id)
    }

    private func insert(_ e: Editor, after: UUID?) -> UUID {
        let id = UUID()
        e.workPageID = id
        e.fileURL = url
        editors[id] = e
        let i = after.flatMap { pageIDs.firstIndex(of: $0) }.map { $0 + 1 } ?? pageIDs.count
        pageIDs.insert(id, at: i)
        structureChanged = true
        return id
    }

    /// ページを消す。最後の 1 ページは消せない
    public func deletePage(_ id: UUID) {
        guard pageIDs.count > 1, let i = pageIDs.firstIndex(of: id) else { return }
        pageIDs.remove(at: i)
        editors[id] = nil
        structureChanged = true
    }

    /// ページを動かす（index は動かしたあとの位置）
    public func movePage(_ id: UUID, to index: Int) {
        guard let i = pageIDs.firstIndex(of: id) else { return }
        let to = min(max(index, 0), pageIDs.count - 1)
        guard to != i else { return }
        pageIDs.remove(at: i)
        pageIDs.insert(id, at: to)
        structureChanged = true
    }

    /// 保存する。新しい作品を一時フォルダーに組み立ててから置き換えるので、途中で失敗しても前の作品は残る。
    /// 変えたページ（と、まだ作品に入っていないページ）だけを書き、ほかは前の作品からコピーする
    public func write(to dest: URL) throws {
        let fm = FileManager.default
        let tmpParent = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: dest, create: true)
        defer { try? fm.removeItem(at: tmpParent) }
        let tmp = tmpParent.appendingPathComponent(dest.lastPathComponent)
        try fm.createDirectory(at: tmp.appendingPathComponent(Work.pagesFolder), withIntermediateDirectories: true)
        try fm.createDirectory(at: tmp.appendingPathComponent(Work.thumbsFolder), withIntermediateDirectories: true)

        for id in pageIDs {
            if let e = editors[id], e.isDirty || !onDisk.contains(id) || url == nil {
                e.commitTransform()
                e.prepareForSave()
                try PSD.write(e.doc).write(to: Work.pageURL(tmp, id, "psd"))
                let info = Work.PageInfo(timeline: e.sidecar.timeline, rig: e.sidecar.rig, publish: e.sidecar.publish)
                if !info.isEmpty {
                    try Work.encoder.encode(info).write(to: Work.pageURL(tmp, id, "json"))
                }
                // サムネイルは作れなくても保存は続ける（一覧で作り直す）
                if let png = e.pageThumbnail().flatMap(ImageUtil.pngData) {
                    try? png.write(to: Work.thumbURL(tmp, id))
                }
            } else if let src = url {
                try fm.copyItem(at: Work.pageURL(src, id, "psd"), to: Work.pageURL(tmp, id, "psd"))
                let json = Work.pageURL(src, id, "json")
                if fm.fileExists(atPath: json.path) { try fm.copyItem(at: json, to: Work.pageURL(tmp, id, "json")) }
                let thumb = Work.thumbURL(src, id)
                if fm.fileExists(atPath: thumb.path) { try? fm.copyItem(at: thumb, to: Work.thumbURL(tmp, id)) }
            }
        }
        var manifest = Work.Manifest()
        manifest.pages = pageIDs.map(Work.Page.init(id:))
        try Work.encoder.encode(manifest).write(to: tmp.appendingPathComponent(Work.manifestName))

        if fm.fileExists(atPath: dest.path) {
            _ = try fm.replaceItemAt(dest, withItemAt: tmp)
        } else {
            try fm.moveItem(at: tmp, to: dest)
        }
        url = dest
        onDisk = Set(pageIDs)
        structureChanged = false
        for e in editors.values { e.markSaved(url: dest) }
    }
}

extension Editor {
    /// ページ一覧のサムネイル（今見えている状態を合成して縮める。長辺 maxSize）
    public func pageThumbnail(maxSize: Int = Work.thumbnailSize) -> CGImage? {
        guard let full = flattenedImage() else { return nil }
        let scale = min(1, Double(maxSize) / Double(max(doc.width, doc.height)))
        let w = max(1, Int((Double(doc.width) * scale).rounded())), h = max(1, Int((Double(doc.height) * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(full, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// 動き（タイムライン・リグ）を持っていて、作品（.npic）として保存する書類
    public var needsWork: Bool { !doc.timeline.isEmpty || !doc.rig.isEmpty }
}

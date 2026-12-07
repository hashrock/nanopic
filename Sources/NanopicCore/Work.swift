import Foundation

/// 作品パッケージ（`作品.npic`）。アニメ・リグ・複数ページを使う作品の形（docs/npic.md）。
/// 絵を描くだけなら素の PSD で、動き（タイムライン・リグ）を持つ書類はこの形で保存する。
///
/// ```
/// 作品.npic/
///   book.json        ← 版番号、ページの順、書き出し設定
///   pages/
///     <id>.psd       ← 1 ページ = 1 PSD。ファイル名はページの ID（並べ替えで改名しない）
///     <id>.json      ← そのページのタイムライン・リグ（なければ置かない）
/// ```
///
/// パッケージは選んだ書類そのものなので、App Sandbox の中でも iPadOS でも、中身を全部読み書きできる
/// （サイドカーのような関連ファイルの仕組みは要らない）。今はページ 1 枚だけを読み書きする。
public enum Work {
    public static let pathExtension = "npic"
    /// Info.plist の UTExportedTypeDeclarations で宣言する型（com.apple.package に準拠）
    public static let typeIdentifier = "com.hashrock.nanopic.work"
    public static let currentVersion = 1

    static let manifestName = "book.json"
    static let pagesFolder = "pages"

    /// book.json
    public struct Manifest: Codable, Equatable, Sendable {
        public var version = Work.currentVersion
        public var pages: [Page] = []
        public var publish: PublishSettings?

        public init() {}

        private enum CodingKeys: String, CodingKey { case version, pages, publish }

        /// 知らない項目や足りない項目があっても読めるようにする
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Work.currentVersion
            pages = try c.decodeIfPresent([Page].self, forKey: .pages) ?? []
            publish = try c.decodeIfPresent(PublishSettings.self, forKey: .publish)
        }
    }

    public struct Page: Codable, Equatable, Sendable {
        public var id: UUID
        public init(id: UUID) { self.id = id }
    }

    /// pages/<id>.json: ページの動き
    public struct PageInfo: Codable, Equatable, Sendable {
        public var timeline: Timeline?
        public var rig: Rig?

        public init(timeline: Timeline? = nil, rig: Rig? = nil) {
            self.timeline = timeline
            self.rig = rig
        }

        public var isEmpty: Bool { (timeline?.isEmpty ?? true) && (rig?.isEmpty ?? true) }

        private enum CodingKeys: String, CodingKey { case timeline, rig }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            timeline = try c.decodeIfPresent(Timeline.self, forKey: .timeline)
            rig = try c.decodeIfPresent(Rig.self, forKey: .rig)
        }
    }

    /// 読み込んだ作品（今はページ 1 枚）。動きと書き出し設定は Editor にサイドカーの形で渡す
    public struct Contents {
        public var doc: DocumentState
        public var sidecar: Sidecar
        public var pageID: UUID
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

    /// 読む（最初のページ）
    public static func read(_ url: URL) throws -> Contents {
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url.appendingPathComponent(manifestName)))
        if manifest.version > currentVersion { throw WorkError.newerVersion(manifest.version) }
        guard let page = manifest.pages.first else { throw WorkError.noPages }
        let doc = try PSD.read(Data(contentsOf: pageURL(url, page.id, "psd")))
        var sidecar = Sidecar()
        // ページの動きが読めなくても絵は開く（次に保存するとき書き直す）
        if let data = try? Data(contentsOf: pageURL(url, page.id, "json")),
           let info = try? JSONDecoder().decode(PageInfo.self, from: data) {
            sidecar.timeline = info.timeline
            sidecar.rig = info.rig
        }
        sidecar.publish = manifest.publish
        return Contents(doc: doc, sidecar: sidecar, pageID: page.id)
    }

    /// 書く。パッケージを丸ごと作り直して置き換える（途中で失敗しても前の作品は残る）
    public static func write(_ doc: DocumentState, sidecar: Sidecar, pageID: UUID, to url: URL) throws {
        var manifest = Manifest()
        manifest.pages = [Page(id: pageID)]
        manifest.publish = sidecar.publish
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

        var pages: [String: FileWrapper] = [:]
        pages[pageID.uuidString + ".psd"] = FileWrapper(regularFileWithContents: try PSD.write(doc))
        let info = PageInfo(timeline: sidecar.timeline, rig: sidecar.rig)
        if !info.isEmpty {
            pages[pageID.uuidString + ".json"] = FileWrapper(regularFileWithContents: try enc.encode(info))
        }
        let root = FileWrapper(directoryWithFileWrappers: [
            manifestName: FileWrapper(regularFileWithContents: try enc.encode(manifest)),
            pagesFolder: FileWrapper(directoryWithFileWrappers: pages),
        ])
        try root.write(to: url, options: .atomic, originalContentsURL: nil)
    }
}

extension Editor {
    /// 動き（タイムライン・リグ）を持っていて、作品（.npic）として保存する書類
    public var needsWork: Bool { !doc.timeline.isEmpty || !doc.rig.isEmpty }
}

extension Editor {
    /// 作品（.npic）を読み込む
    public func load(work: Work.Contents, url: URL) {
        load(work.doc, url: url, sidecar: work.sidecar, workPageID: work.pageID)
    }

    /// 作品（.npic）として書く。保存済みにはしない（呼び出し側で markSaved）
    public func writeWork(to url: URL) throws {
        commitTransform()
        prepareForSave()
        let id = workPageID ?? UUID()
        try Work.write(doc, sidecar: sidecar, pageID: id, to: url)
        workPageID = id
    }
}

import AppKit
import NanopicAgent
import NanopicCore
import NanopicUI
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class AppState {
    /// 開いている書類（タブの並び順）。いつも 1 つ以上ある。足し引き・切り替えは Documents.swift の addDocument・closeDocument・activate で
    var documents: [DocumentSession]
    /// 表示・編集している書類
    var activeDocument: DocumentSession
    /// 表示・編集している書類のエディター。書類を切り替えると変わる
    var editor: Editor { activeDocument.editor }
    /// 表示倍率（ステータスバー表示用。実体は CanvasView）
    var zoom: Double = 1
    var rotationDegrees: Double = 0
    var cursorCanvasPoint: CGPoint?
    var showNewDocumentSheet = false
    /// 開いている補正パネル
    var adjustmentKind: AdjustmentKind?
    /// 書き出し設定を開いている間の設定（OK で作品に入れる）
    var publishDraft: PublishSettings?
    /// ペンの筆圧カーブ（この端末だけの設定）
    var pressureCurve = PressureCurve.load() {
        didSet { pressureCurve.save() }
    }
    /// この起動中に保存パネルで選んだ書き出し先（Sandbox の中でも、終了するまでは書ける）
    @ObservationIgnored var publishGranted: Set<String> = []
    /// ステータスバーに少しの間だけ出す知らせ
    var statusMessage: String?
    @ObservationIgnored var statusToken: UUID?
    /// 描くモード／リグモード
    var mode = WorkMode.draw
    /// カーソルの位置に、ブラシの大きさの円を出す
    var showsBrushCursor = UserDefaults.standard.object(forKey: "brushCursor") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showsBrushCursor, forKey: "brushCursor")
            canvasView?.requestDisplay()
        }
    }
    /// 描くモードでもタイムラインを出す（パラパラ用）。リグモードではいつも出す。起動したときはいつも閉じている
    var showsTimelineInDraw = false {
        didSet {
            if !timelineOpen { stopPlayback(); timelineSelection = []; timelineFocused = false }
            editor.timelineOpen = timelineOpen
            canvasView?.requestDisplay()
        }
    }
    var timelineOpen: Bool { isWork && (mode == .rig || showsTimelineInDraw) }
    /// 今の書類が作品か。タイムライン・リグ・ページの UI は作品でだけ出す（docs/npic.md「一枚絵と作品の画面」）
    var isWork: Bool { activeDocument.book != nil }
    /// 新規作成のしかた（設定 ＞ 新規作成）
    var newDocumentPreferences = NewDocumentPreferences.load() {
        didSet { if newDocumentPreferences != oldValue { newDocumentPreferences.save() } }
    }
    /// パネルの出し入れと左右の配置（設定 ＞ 画面）
    var panelLayout = AppState.loadPanelLayout() {
        didSet { if panelLayout != oldValue { savePanelLayout() } }
    }
    /// 最後に触ったのがタイムライン（このときは ⌘C・⌘V・Delete がキーに効く）。キャンバスを触ると外れる
    @ObservationIgnored var timelineFocused = false
    @ObservationIgnored var toolBeforeRig: Tool?
    /// タイムラインで選んでいるキーと、コピーしたキー
    var timelineSelection: Set<TimelineKeyRef> = []
    @ObservationIgnored var timelineClipboard: TimelineClipboard?
    /// 形を記録する対象のパラメータ（キャンバス上のデフォーマのハンドルで形を決める）
    var editingParameter: String?
    /// ハンドルを出すデフォーマを 1 つに絞る（nil なら編集中のレイヤーと親フォルダーのデフォーマ全部）
    var selectedDeformer: String? {
        didSet { if selectedDeformer != oldValue { canvasView?.selectedDeformerHandles = []; canvasView?.requestDisplay() } }
    }
    /// リグモードで指している（カーソルを乗せている）パラメータ・デフォーマ・レイヤー。関係するものを光らせる
    var rigHover: RigLinkTarget? {
        didSet { if rigHover != oldValue { canvasView?.requestDisplay() } }
    }
    /// 動画の書き出し中（シートを出す）
    var movieExport: MovieExportProgress?
    var isPlaying = false
    /// リグモードで、振り向くリグにカーソルの方を向かせる
    var followsCursor = false
    @ObservationIgnored var playTimer: Timer?
    var shortcuts = ShortcutMap.defaults
    /// ショートカットの入力待ち（この間は単キーのショートカットを無効にする）
    var isRecordingShortcut = false
    @ObservationIgnored weak var canvasView: CanvasView?
    /// エージェント連携の状態表示
    var mcpStatus = LA("停止中")
    /// 設定画面の再描画用（UserDefaults の値は Observation で追えないため）
    var mcpSettingsVersion = 0
    @ObservationIgnored private(set) lazy var agent = makeAgentToolbox()
    @ObservationIgnored private(set) lazy var mcp: MCPServer = {
        let s = MCPServer(toolbox: agent)
        s.onStatusChange = { [weak self] in self?.mcpStatus = $0 }
        return s
    }()
    @ObservationIgnored var thumbCache: [UUID: (version: Int, image: NSImage)] = [:]
    /// ページのサムネイル（ページの ID ごと。revision が -1 なら作品のファイルから読んだもの）
    @ObservationIgnored var pageThumbCache: [UUID: (revision: Int, time: Date, image: NSImage)] = [:]
    /// 間引いて古いサムネイルを返したあと、作り直すために上げる（ページパネルが読む）
    var pageThumbTick = 0
    @ObservationIgnored var pageThumbRefreshPending = false
    /// ブラシ・消しゴム・パレットを iCloud で Mac と iPad の間で同期する
    var syncEnabled = false
    /// 最近開いたファイル（ファイル ＞ 最近使った項目を開く）。この Mac の中だけに持ち、iCloud では同期しない
    var recentEntries: [RecentFiles.Entry] = []
    @ObservationIgnored let recentFiles = RecentFiles()
    /// 最近使った項目から開いたファイルのアクセス権（Sandbox の中で上書き保存できるよう、終了するまで持つ）
    @ObservationIgnored private var recentAccess: Set<URL> = []
    @ObservationIgnored private var sync: PreferenceSync?

    init() {
        let first = DocumentSession(editor: Editor(), name: L("無題"))
        first.isLaunchPlaceholder = true
        documents = [first]
        activeDocument = first
        startSync()
        loadPreferences()
        loadUserTips()
        refreshRecentFiles()
    }

    // MARK: - サムネイル

    func thumbnail(for node: LayerNode) -> NSImage? {
        guard node.kind == .raster else { return nil }
        if let c = thumbCache[node.id], c.version == node.contentVersion { return c.image }
        let doc = editor.doc
        guard let cg = ImageUtil.thumbnail(tiles: node.tiles, docWidth: doc.width, docHeight: doc.height, maxSize: 48) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        thumbCache[node.id] = (node.contentVersion, img)
        return img
    }

    // MARK: - 設定の保存

    private let brushesKey = "brushes.v1"
    private let erasersKey = "erasers.v1"

    func savePreferences() {
        let enc = JSONEncoder()
        if let d = try? enc.encode(editor.brushes) { UserDefaults.standard.set(d, forKey: brushesKey) }
        if let d = try? enc.encode(editor.erasers) { UserDefaults.standard.set(d, forKey: erasersKey) }
        if let d = try? enc.encode(editor.grid) { UserDefaults.standard.set(d, forKey: "grid.v1") }
        if let d = try? enc.encode(editor.fillSettings) { UserDefaults.standard.set(d, forKey: "fill.v1") }
        if let d = try? enc.encode(editor.textSettings) { UserDefaults.standard.set(d, forKey: "text.v1") }
        if let d = try? enc.encode(shortcuts) { UserDefaults.standard.set(d, forKey: "shortcuts.v1") }
        UserDefaults.standard.set(editor.palette.map(HexColor.format), forKey: "palette.v1")
        sync?.push()
    }

    // MARK: - 設定の同期（iCloud）

    func setSyncEnabled(_ on: Bool) {
        sync?.setEnabled(on)
        syncEnabled = sync?.isEnabled ?? false
    }

    /// ほかの端末で変わった設定を読み直す
    private func reloadSyncedPreferences() {
        loadPreferences()
        editor.activeBrushIndex = min(editor.activeBrushIndex, max(0, editor.brushes.count - 1))
        editor.activeEraserIndex = min(editor.activeEraserIndex, max(0, editor.erasers.count - 1))
    }

    private func startSync() {
        let s = PreferenceSync { [weak self] in self?.reloadSyncedPreferences() }
        s.pullOnLaunch()
        sync = s
        syncEnabled = s.isEnabled
    }

    private func loadPreferences() {
        let dec = JSONDecoder()
        if let d = UserDefaults.standard.data(forKey: brushesKey), let b = try? dec.decode([BrushSettings].self, from: d), !b.isEmpty {
            editor.brushes = b
        }
        // 後から追加したプリセット（指先ぼかし・ぼかし・ゆがみ）を既存の保存データにも 1 度だけ追加
        if UserDefaults.standard.integer(forKey: "presets.version") < 2 {
            let names = Set(editor.brushes.map(\.name))
            editor.brushes += BrushSettings.effectPresets.filter { !names.contains($0.name) }
            UserDefaults.standard.set(2, forKey: "presets.version")
        }
        if let d = UserDefaults.standard.data(forKey: erasersKey), let b = try? dec.decode([BrushSettings].self, from: d), !b.isEmpty {
            editor.erasers = b
        }
        if let d = UserDefaults.standard.data(forKey: "grid.v1"), let g = try? dec.decode(GridSettings.self, from: d) {
            editor.grid = g
        }
        if let d = UserDefaults.standard.data(forKey: "fill.v1"), let f = try? dec.decode(FillSettings.self, from: d) {
            editor.fillSettings = f
        }
        if let d = UserDefaults.standard.data(forKey: "text.v1"), let t = try? dec.decode(TextSettings.self, from: d) {
            editor.textSettings = t
        }
        if let d = UserDefaults.standard.data(forKey: "shortcuts.v1"), let m = try? dec.decode(ShortcutMap.self, from: d) {
            shortcuts = m
        }
        // 後から足したツール（文字）の既定のキーを、保存してある割り当てにも 1 度だけ足す
        if UserDefaults.standard.integer(forKey: "shortcuts.version") < 2 {
            shortcuts.addDefaults(for: [.tool(.text)])
            UserDefaults.standard.set(2, forKey: "shortcuts.version")
        }
        if let p = UserDefaults.standard.stringArray(forKey: "palette.v1") {
            editor.palette = p.compactMap(HexColor.parse)
        }
    }

    // MARK: - ショートカット

    func setShortcut(_ chord: KeyChord?, for target: ShortcutTarget) {
        shortcuts.assign(chord, to: target)
        shortcuts.prune(validPresets: Set((editor.brushes + editor.erasers).map(\.id)))
        savePreferences()
    }

    func resetShortcuts() {
        shortcuts = .defaults
        savePreferences()
    }

    /// 表示用（"B, P" のように）。割り当てがなければ nil
    func shortcutLabel(_ target: ShortcutTarget) -> String? {
        let c = shortcuts.chords(for: target)
        return c.isEmpty ? nil : c.map(\.displayName).joined(separator: ", ")
    }

    func resetBrushPresets() {
        editor.brushes = BrushSettings.defaultPresets
        editor.erasers = BrushSettings.defaultErasers
        editor.activeBrushIndex = 0
        editor.activeEraserIndex = 0
        savePreferences()
    }

    // MARK: - ブラシ先端画像

    private var tipsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Nanopic/tips", isDirectory: true)
    }

    private func loadUserTips() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: tipsDirectory, includingPropertiesForKeys: nil) else { return }
        for url in files where url.pathExtension.lowercased() == "png" {
            let name = url.deletingPathExtension().lastPathComponent
            if let tip = BrushTip(id: "user:" + name, name: name, url: url) {
                editor.addTip(tip)
            }
        }
    }

    /// 画像を選んでブラシ先端として登録し、現在のブラシに設定する
    func importBrushTip() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .bmp, .gif]
        panel.message = L("ブラシ先端にする画像を選択（透明部分があればアルファ、なければ黒い部分が濃く塗られます）")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let name = url.deletingPathExtension().lastPathComponent
        guard let tip = BrushTip(id: "user:" + name, name: name, url: url) else {
            showError(L("画像を読み込めませんでした"))
            return
        }
        try? FileManager.default.createDirectory(at: tipsDirectory, withIntermediateDirectories: true)
        let dest = tipsDirectory.appendingPathComponent(name + ".png")
        if let img = ImageUtil.loadImage(url: url), let data = ImageUtil.pngData(img) {
            try? data.write(to: dest)
        }
        editor.addTip(tip)
        var b = editor.currentBrush
        b.tipID = tip.id
        editor.currentBrush = b
    }

    // MARK: - ファイル

    /// 新しい書類をタブで作る
    func newDocument(width: Int, height: Int) {
        let w = min(max(width, 1), 12000), h = min(max(height, 1), 12000)
        // 設定で「前回作ったサイズ」にしていれば、次はこのサイズで作る
        UserDefaults.standard.set([w, h], forKey: "newDocumentSize.v1")
        addDocument(DocumentSession(editor: Editor(width: w, height: h), name: nextUntitledName()), replacesPlaceholder: false)
    }

    /// 最後に新規作成したサイズ（はじめは 1920 × 1080）
    static var lastNewDocumentSize: (width: Int, height: Int) {
        let a = UserDefaults.standard.array(forKey: "newDocumentSize.v1") as? [Int] ?? []
        return a.count == 2 ? (a[0], a[1]) : (1920, 1080)
    }

    func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.nanopicWork, UTType(filenameExtension: "psd")!, UTType(filenameExtension: "psb") ?? .data, .png, .jpeg, .tiff, .bmp, .gif]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { open(url: url) }
    }

    static let openableExtensions: Set<String> = [Work.pathExtension, "psd", "psb", "png", "jpg", "jpeg", "tif", "tiff", "bmp", "gif", "heic", "webp"]

    static func isOpenable(_ url: URL) -> Bool {
        url.isFileURL && openableExtensions.contains(url.pathExtension.lowercased())
    }

    /// ウィンドウにドロップされたファイルを開く（1 つずつタブで）。Option を押しながらなら画像を新規レイヤーとして追加。
    @discardableResult
    func openDropped(_ urls: [URL], asLayer: Bool) -> Bool {
        let urls = urls.filter(Self.isOpenable)
        guard !urls.isEmpty else { return false }
        // ドラッグ操作の途中でモーダルを出さないよう、次のランループで処理する
        DispatchQueue.main.async { [self] in
            NSApp.activate(ignoringOtherApps: true)
            for url in urls {
                let ext = url.pathExtension.lowercased()
                if asLayer && ext != "psd" && ext != "psb" {
                    if let img = ImageUtil.loadImage(url: url) {
                        editor.addImageLayer(name: url.deletingPathExtension().lastPathComponent, image: img)
                    } else {
                        showError(L("画像を読み込めませんでした"))
                    }
                } else {
                    open(url: url)
                }
            }
        }
        return true
    }

    func open(url: URL) {
        // サイドカー（作品.nanopic）を渡されたら、隣の PSD を開く
        if url.pathExtension.lowercased() == Sidecar.pathExtension {
            let psd = url.deletingPathExtension().appendingPathExtension("psd")
            guard FileManager.default.isReadableFile(atPath: psd.path) else {
                showError(L("「\(url.lastPathComponent)」は「\(psd.lastPathComponent)」に付く情報のファイルです。「\(psd.lastPathComponent)」のほうを開いてください"))
                return
            }
            return open(url: psd)
        }
        do {
            try load(url: url)
        } catch {
            showError(L("ファイルを開けませんでした: \(String(describing: error))"))
        }
    }

    /// ファイルを新しいタブで開く。もう開いていれば、そのタブに切り替える（確認や警告は出さない）
    func load(url: URL) throws {
        if let open = document(openedFrom: url) {
            activate(open)
            noteRecentFile(url)
            return
        }
        let ext = url.pathExtension.lowercased()
        // 中身はすぐ読み込んだ書類で置き換えるので、最初の書類は小さくしておく
        var newEditor = Editor(width: 1, height: 1)
        var book: WorkBook?
        if ext == Work.pathExtension {
            let b = try WorkBook(contentsOf: url)
            newEditor = try b.editor(b.pageIDs[0])
            book = b
        } else if ext == "psd" || ext == "psb" {
            let data = try Data(contentsOf: url)
            let doc = try PSD.read(data)
            // サイドカー（作品.nanopic。なければ古い名前の 作品.nanopic.json）が読めなくても PSD は開く。
            // 壊れたサイドカーは、次に保存するとき書き直す
            let sidecar = (try? Sidecar.read(for: url)) ?? nil
            newEditor.load(doc, url: url, sidecar: sidecar ?? Sidecar())
            newEditor.adoptStoredPublishSettings(for: url)
            // 1.x のサイドカーにタイムライン・リグがあれば、作品として開く（保存は .npic。元の PSD とサイドカーは残る）
            if newEditor.needsWork { book = WorkBook(editor: newEditor) }
        } else {
            guard let img = ImageUtil.loadImage(url: url),
                  let doc = Editor.document(from: img, name: url.deletingPathExtension().lastPathComponent) else {
                throw NSError(domain: "Nanopic", code: 1, userInfo: [NSLocalizedDescriptionKey: L("画像を読み込めませんでした")])
            }
            newEditor.load(doc, url: nil)
        }
        let session = DocumentSession(editor: newEditor, name: url.lastPathComponent)
        session.book = book
        session.openedFrom = url
        addDocument(session, replacesPlaceholder: true)
        noteRecentFile(url)
    }

    /// 上書きする。動き（タイムライン・リグ）を持つ書類を PSD に上書きはしない（1.x のサイドカー付き PSD を開いたときなど）。
    /// そのときは保存パネルで作品（.npic）を勧める。元の PSD とサイドカーはそのまま残る
    @discardableResult
    func save() -> Bool {
        if let url = activeDocument.fileURL {
            switch url.pathExtension.lowercased() {
            case Work.pathExtension: return write(to: url)
            case "psd" where !mustSaveAsWork: return write(to: url)
            default: break
            }
        }
        return saveAs()
    }

    /// 作品（.npic）にしか保存できない: 作品（ページの列）を持つか、動き（タイムライン・リグ）を持つ
    var mustSaveAsWork: Bool { activeDocument.book != nil || editor.needsWork }

    /// 保存の形を選ぶ: 作品にしか保存できない書類は作品（.npic）、ほかは PSD
    var saveType: UTType { mustSaveAsWork ? .nanopicWork : UTType(filenameExtension: "psd")! }

    @discardableResult
    func saveAs() -> Bool {
        saveAs(type: saveType)
    }

    private func saveAs(type: UTType) -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = activeDocument.fileURL?.deletingPathExtension().lastPathComponent
            ?? (activeDocument.name as NSString).deletingPathExtension
        if type == .nanopicWork, activeDocument.fileURL?.pathExtension.lowercased() == "psd" {
            if (activeDocument.book?.pageIDs.count ?? 1) > 1 {
                panel.message = L("ページが複数あるので、作品（.npic）として保存します。元のファイルはそのまま残ります")
            } else if editor.needsWork {
                panel.message = L("タイムラインかリグがあるので、作品（.npic）として保存します。元のファイルはそのまま残ります")
            }
        }
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        return write(to: url)
    }

    /// 今のページを素の PSD として書き出す（スイッチの印は入り、タイムラインとリグは入らない）。
    /// 開いている書類の保存先や、保存していない状態は変えない
    func exportPSD() {
        editor.commitTransform()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "psd")!]
        panel.nameFieldStringValue = editor.fileURL?.deletingPathExtension().lastPathComponent
            ?? (activeDocument.name as NSString).deletingPathExtension
        if editor.needsWork {
            panel.message = L("タイムラインとリグは入りません。レイヤーとスイッチフォルダーだけを書き出します")
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try writePSDCopy(to: url)
            flashStatus(L("「\(url.lastPathComponent)」に書き出しました"))
        } catch {
            showError(L("書き出しに失敗しました: \(String(describing: error))"))
        }
    }

    /// PSD の写しを書く（サイドカーは書かない。保存先や保存済みの状態は変えない）
    func writePSDCopy(to url: URL) throws {
        editor.commitTransform()
        editor.prepareForSave()
        try PSD.write(editor.doc).write(to: url, options: .atomic)
    }

    private func write(to url: URL) -> Bool {
        do {
            if url.pathExtension.lowercased() == Work.pathExtension {
                try writeWork(to: url)
            } else {
                try writePSD(to: url)
            }
            return true
        } catch {
            showError(L("保存に失敗しました: \(String(describing: error))"))
            return false
        }
    }

    /// PSD で保存する（警告は出さない）。作品は断る（作品から一枚絵へは戻さない。素の PSD は「PSD として書き出し」で作る）。
    /// 1.x のサイドカー付き PSD を開いた作品の保存先は元の PSD なので、ここで断らないと元の PSD とサイドカーを書き換えてしまう
    func writePSD(to url: URL) throws {
        if activeDocument.book != nil {
            throw NSError(domain: "Nanopic", code: 2, userInfo: [NSLocalizedDescriptionKey: L("作品は PSD に保存できません。PSD として書き出しを使ってください")])
        }
        editor.commitTransform()
        editor.prepareForSave()
        let data = try PSD.write(editor.doc)
        try data.write(to: url, options: .atomic)
        // 2.0: 素の PSD にはサイドカーを作らない（1.x のサイドカーがあれば書き直す）。書き出し設定はアプリの設定へ
        try editor.sidecar.writeIfPresent(for: url)
        PublishStore().set(editor.doc.publish, for: url)
        editor.markSaved(url: url)
        // 別の名前で保存した。同じファイルを開いているほかのタブがあっても、こちらを開いているものとして扱う
        activeDocument.openedFrom = url
        noteRecentFile(url)
    }

    /// 作品（.npic）として保存する（警告は出さない）
    func writeWork(to url: URL) throws {
        let book = activeDocument.book ?? WorkBook(editor: editor)
        try book.write(to: url)
        if activeDocument.book == nil {
            activeDocument.book = book
            // 保存で作品になった。makeWork と同じく、タイムラインの開閉を Editor に伝える
            editor.timelineOpen = timelineOpen
        }
        activeDocument.openedFrom = url
        noteRecentFile(url)
    }

    // MARK: - 最近使った項目

    /// 一覧と、それぞれ開けるかを読み直す（アプリが前に来たときにも呼ぶ。Finder で消した・動かしたファイルを反映する）
    func refreshRecentFiles() {
        recentEntries = recentFiles.entries()
    }

    func noteRecentFile(_ url: URL) {
        recentFiles.add(url)
        refreshRecentFiles()
    }

    func openRecentFile(_ entry: RecentFiles.Entry) {
        guard let url = recentFiles.resolve(entry.item) else {
            showError(L("「\(entry.item.name)」が見つかりません。移動したか削除された可能性があります"))
            refreshRecentFiles()
            return
        }
        if !recentAccess.contains(url), url.startAccessingSecurityScopedResource() { recentAccess.insert(url) }
        open(url: url)
    }

    func clearRecentFiles() {
        recentFiles.clear()
        refreshRecentFiles()
    }

    func exportPNG() {
        editor.commitTransform()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = editor.fileURL?.deletingPathExtension().lastPathComponent ?? L("無題")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let img = editor.flattenedImage(), let data = ImageUtil.pngData(img) else { return }
        do {
            try data.write(to: url)
        } catch {
            showError(L("書き出しに失敗しました: \(String(describing: error))"))
        }
    }

    func importImageAsLayer() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .bmp, .gif]
        guard panel.runModal() == .OK, let url = panel.url, let img = ImageUtil.loadImage(url: url) else { return }
        editor.addImageLayer(name: url.deletingPathExtension().lastPathComponent, image: img)
    }

    func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.runModal()
    }
}

extension UTType {
    /// 作品（.npic）。Info.plist で宣言していない（swift run の）ときは、拡張子から作る
    static let nanopicWork = UTType(Work.typeIdentifier) ?? UTType(filenameExtension: Work.pathExtension, conformingTo: .package)!
}

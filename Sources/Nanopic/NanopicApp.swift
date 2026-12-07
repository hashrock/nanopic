import AppKit
import NanopicCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var state: AppState? {
        didSet {
            // 書類を渡されて起動したときは、画面ができる前に application(_:open:) が来る。画面ができてから開く
            guard let state, !pendingURLs.isEmpty else { return }
            let urls = pendingURLs
            pendingURLs = []
            DispatchQueue.main.async { for url in urls { state.open(url: url) } }
        }
    }
    private var pendingURLs: [URL] = []
    /// メインウィンドウを開く（SwiftUI の openWindow。メニューを組み立てるときに AppCommands が入れる）
    var openMainWindow: (@MainActor @Sendable () -> Void)? {
        didSet {
            guard wantsMainWindow, let openMainWindow else { return }
            wantsMainWindow = false
            DispatchQueue.main.async { openMainWindow() }
        }
    }
    private var wantsMainWindow = false
    private var keyMonitor: Any?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // ペンタブレットの全サンプルを受け取る（イベントの間引きを無効化）
        NSEvent.isMouseCoalescingEnabled = false
        NSApp.setActivationPolicy(.regular)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] e in
            // `self?.handleKey(e) ?? e` だと処理済み（nil）のキーまで流れてビープが鳴る
            // ローカルのイベント監視はメインスレッドで呼ばれる。handleKey は e をそのまま返すか nil（処理済み）を返す
            let passThrough = MainActor.assumeIsolated {
                guard let self else { return true }
                return self.handleKey(e) != nil
            }
            return passThrough ? e : nil
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // ほかのアプリ（Finder）でファイルを消したり動かしたりしたかもしれないので、最近使った項目を見直す
        state?.refreshRecentFiles()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let state else { return .terminateNow }
        state.savePreferences()
        return state.confirmCloseAll() ? .terminateNow : .terminateCancel
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        guard let state else {
            // 書類を渡されて起動した。開くイベントを SwiftUI に渡していないので、ウィンドウは自分で開く
            pendingURLs += urls
            if let openMainWindow {
                DispatchQueue.main.async { openMainWindow() }
            } else {
                wantsMainWindow = true
            }
            return
        }
        // 1 つずつタブで開く（開いているものはそのタブに切り替える）
        for url in urls { state.open(url: url) }
    }

    /// 単キーのショートカット（テキスト入力中は無視）
    private func handleKey(_ e: NSEvent) -> NSEvent? {
        guard let state, let canvas = state.canvasView, e.window === canvas.window, !state.isRecordingShortcut else { return e }
        if let tv = e.window?.firstResponder as? NSTextView, tv.isEditable { return e }
        let editor = state.editor
        let flags = e.modifierFlags.intersection([.command, .option, .control, .shift])
        if e.keyCode == 49 { // space
            if e.type == .keyDown {
                if !e.isARepeat { canvas.setSpaceHeld(true) }
            } else {
                canvas.setSpaceHeld(false)
            }
            return nil
        }
        if e.type == .keyUp {
            canvas.toolKeyUp(e)
            return e
        }
        if flags == [.command, .option] && e.keyCode == 5 { // ⌘⌥G: クリッピング
            if let l = editor.doc.activeLayer {
                let v = !l.clipping
                editor.setTargetLayersProperty(label: L("クリッピング")) { $0.clipping = v }
            }
            return nil
        }
        // ⌥⌘T: リグモードの入り切り（メニューのショートカットが効かないことがあるので、ここでも受ける）
        if flags == [.command, .option], e.charactersIgnoringModifiers?.lowercased() == "t", state.isWork {
            state.setMode(state.mode == .rig ? .draw : .rig)
            return nil
        }
        // タイムラインのキーのコピー・貼り付け（リグモード、または描くモードでタイムラインを触った直後）
        let keysFocused = state.mode == .rig || (state.timelineOpen && state.timelineFocused)
        if keysFocused && flags == [.command] {
            if e.keyCode == 8, !state.timelineSelection.isEmpty { // ⌘C
                state.timelineClipboard = editor.copyKeys(state.timelineSelection)
                return nil
            }
            if e.keyCode == 9, let clip = state.timelineClipboard, !clip.isEmpty { // ⌘V: 今のコマを先頭に
                state.timelineSelection = editor.pasteKeys(clip, at: editor.currentFrame)
                return nil
            }
        }
        if flags == [.command] {
            switch e.keyCode {
            case 39: // ⌘'（JIS では ⌘:）: グリッド
                editor.grid.visible.toggle()
                canvas.requestDisplay()
                return nil
            case 24, 41: // ⌘=（JIS では ⌘^）/ ⌘; : ズームイン（JIS 配列でも Shift なしで押せるように）
                canvas.zoomStep(true)
                return nil
            case 27: // ⌘-
                canvas.zoomStep(false)
                return nil
            default:
                break
            }
        }
        if flags.contains(.command) || flags.contains(.control) { return e }
        switch e.keyCode {
        case 36, 76: // return
            if state.adjustmentKind != nil { state.closeAdjustment(commit: true); return nil }
            if state.publishDraft != nil, !(NSApp.keyWindow?.firstResponder is NSText) { state.closePublishSettings(commit: true); return nil }
            if editor.floating != nil { editor.commitTransform(); return nil }
            return e
        case 53: // escape
            if state.adjustmentKind != nil { state.closeAdjustment(commit: false); return nil }
            if state.publishDraft != nil { state.closePublishSettings(commit: false); return nil }
            if editor.floating != nil { editor.cancelTransform(); return nil }
            canvas.cancelInteraction()
            return nil
        case 51, 117: // delete
            if keysFocused {
                // タイムラインで選んでいるキーを消す
                editor.deleteKeys(state.timelineSelection)
                state.timelineSelection = []
                return nil
            }
            // ⌥Delete は「塗りつぶし（描画色）」（メニューより先にここへ来るので、ここで振り分ける）
            if flags == [.option] { editor.fillSelection() } else { editor.clearSelectionContent() }
            return nil
        case 123, 124, 125, 126: // 矢印: 変形中なら 1px 移動
            if let f = editor.floating {
                editor.recordTransformStep()
                var p = f.params
                let d: Double = flags.contains(.shift) ? 10 : 1
                switch e.keyCode {
                case 123: p.tx -= d
                case 124: p.tx += d
                case 125: p.ty += d
                default: p.ty -= d
                }
                editor.updateTransform(p)
                return nil
            }
            // オブジェクト選択: 選んでいる文字レイヤーを 1px（Shift で 10px）動かす
            if editor.tool == .object, let l = editor.doc.activeLayer, l.text != nil {
                let d: Double = flags.contains(.shift) ? 10 : 1
                switch e.keyCode {
                case 123: editor.nudgeText(l.id, by: CGPoint(x: -d, y: 0))
                case 124: editor.nudgeText(l.id, by: CGPoint(x: d, y: 0))
                case 125: editor.nudgeText(l.id, by: CGPoint(x: 0, y: d))
                default: editor.nudgeText(l.id, by: CGPoint(x: 0, y: -d))
                }
                return nil
            }
            return e
        default:
            break
        }
        guard let chord = KeyChord(event: e) else { return e }
        // タイムラインを出していれば「,」「.」で前後のコマへ（ショートカットに割り当てていなければ）
        if state.timelineOpen, ["," , "."].contains(chord.key), chord == KeyChord(chord.key), state.shortcuts.target(for: chord) == nil {
            let t = editor.timeline
            var f = editor.currentFrame + (chord.key == "," ? -1 : 1)
            if t.loop { f = (f + t.frameCount) % t.frameCount } else { f = min(max(f, 0), t.frameCount - 1) }
            state.stopPlayback()
            editor.goToFrame(f)
            return nil
        }
        // リグモードでは描くツールに切り替えない
        if state.mode == .rig {
            if case let .tool(t)? = state.shortcuts.target(for: chord), AppState.rigTools.contains(t), !e.isARepeat {
                canvas.toolKeyDown(e, target: .tool(t))
                return nil
            }
            return ["x", "[", "]"].contains(chord.key) ? nil : e
        }
        if let target = state.shortcuts.target(for: chord) {
            if !e.isARepeat { canvas.toolKeyDown(e, target: target) }
            canvas.requestDisplay()
            return nil
        }
        switch chord.key {
        case "x": editor.swapColors()
        case "[": editor.setBrushSize(editor.currentBrush.size / 1.15)
        case "]": editor.setBrushSize(editor.currentBrush.size * 1.15)
        case "r" where flags.contains(.shift): canvas.resetRotation()
        default: return e
        }
        canvas.requestDisplay()
        return nil
    }
}

extension KeyChord {
    /// キー入力から作る（⌘・⌃ 付きや文字のないキーは nil）
    init?(event e: NSEvent) {
        let flags = e.modifierFlags
        guard flags.isDisjoint(with: [.command, .control]), let c = e.charactersIgnoringModifiers?.lowercased(), c.count == 1,
              let scalar = c.unicodeScalars.first, scalar.value >= 0x20, scalar.value < 0xF700 else { return nil }
        self.init(c, shift: flags.contains(.shift), option: flags.contains(.option))
    }
}

/// 未保存のままウィンドウを閉じようとしたら、ウィンドウを残したまま終了確認を出す。
/// SwiftUI が設定したウィンドウの delegate に割り込み、それ以外のメッセージは元の delegate に転送する
final class WindowCloseGuard: NSObject, NSWindowDelegate {
    weak var window: NSWindow?
    private weak var original: NSWindowDelegate?
    private let state: AppState

    init(window: NSWindow, state: AppState) {
        self.window = window
        self.original = window.delegate
        self.state = state
        super.init()
        window.delegate = self
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if original?.windowShouldClose?(sender) == false { return false }
        // メインウィンドウを閉じたらアプリを終了する（未保存の確認は applicationShouldTerminate に任せる）。
        // ウィンドウだけ閉じると、設定ウィンドウが開いていたときにそれだけが残ってアプリが終わらない
        NSApp.terminate(nil)
        return false
    }

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        original?.responds(to: aSelector) == true ? original : super.forwardingTarget(for: aSelector)
    }
}

@main
struct NanopicApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var state: AppState

    init() {
        // Bundle ID を dev.hashrock.nanopic から com.hashrock.nanopic に変えた。設定を読む前に、古い ID の設定を引き継ぐ。
        // ブラシ先端画像（Application Support/Nanopic/tips）は Bundle ID によらない場所なので、そのまま使える
        if let id = Bundle.main.bundleIdentifier, id != Self.legacyBundleID {
            LegacyDefaults.migrate(from: Self.legacyBundleID, to: id)
        }
        _state = State(initialValue: AppState())
    }

    static let legacyBundleID = "dev.hashrock.nanopic"

    var body: some Scene {
        Window("Nanopic", id: "main") {
            ContentView(state: state)
                .onAppear {
                    delegate.state = state
                    if state.mcpEnabled { state.applyMCPSetting() }
                }
        }
        .defaultSize(width: 1400, height: 900)
        // 書類を開くイベント（Finder や open コマンドから渡された PSD）は AppDelegate で受ける。
        // SwiftUI に任せると、ウィンドウを閉じて作り直そうとして、起動時はウィンドウが出ず（出し直してもキャンバスが描かれない）、
        // 起動中はウィンドウが閉じてアプリごと終了する
        .handlesExternalEvents(matching: [])
        .commands { AppCommands(state: state, delegate: delegate) }
        Settings {
            SettingsView(state: state)
        }
    }
}

struct AppCommands: Commands {
    let state: AppState
    let delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow
    var editor: Editor { state.editor }

    var body: some Commands {
        // ウィンドウがまだないとき（書類を渡されて起動したとき）に AppDelegate から開けるようにする
        let _ = { delegate.openMainWindow = { openWindow(id: "main") } }()
        CommandGroup(after: .appSettings) {
            Toggle(LA("エージェント連携（MCP）"), isOn: Binding(get: { _ = state.mcpSettingsVersion; return state.mcpEnabled },
                                                     set: { state.mcpEnabled = $0 }))
        }
        CommandGroup(replacing: .newItem) {
            Button(state.newDocumentPreferences.asksSize ? L("新規...") : L("新規")) { state.newDocumentFromCommand() }
                .keyboardShortcut("n")
            Button("サイズを指定して新規…") { state.showNewDocumentSheet = true }
            Button("開く...") { state.open() }
                .keyboardShortcut("o")
            // 一覧は AppCommands の body で読む（メニューの中の View で読んでも、変わったときに作り直されない）
            RecentFilesMenu(state: state, entries: state.recentEntries)
            Divider()
            // 書類が 1 つだけのときはウィンドウを閉じる（アプリも終わる）。
            // 設定などほかのウィンドウが前にあれば、そのウィンドウを閉じる
            Button("閉じる") {
                if let key = NSApp.keyWindow, key !== state.canvasView?.window {
                    key.performClose(nil)
                } else {
                    state.closeDocument(state.activeDocument)
                }
            }
            .keyboardShortcut("w")
        }
        CommandGroup(replacing: .saveItem) {
            Button("保存") { state.save() }
                .keyboardShortcut("s")
            Button("別名で保存...") { state.saveAs() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            Button("作品にする") { state.makeWork() }
                .disabled(state.isWork)
            Button("PSD として書き出し...") { state.exportPSD() }
            Divider()
            Button("書き出し設定...") { state.openPublishSettings() }
            Button("書き出す") { state.publishNow() }
                .keyboardShortcut("e", modifiers: [.command, .option])
            Button("PNG として書き出し...") { state.exportPNG() }
                .keyboardShortcut("e", modifiers: [.command, .shift, .option])
            if state.isWork {
                Menu("動画を書き出し") {
                    ForEach(MovieFormat.allCases, id: \.self) { f in
                        Button(L("\(f.displayName)...")) { state.exportMovie(f) }
                    }
                }
                .disabled(editor.timeline.isEmpty)
            }
            Button("画像をレイヤーとして読み込み...") { state.importImageAsLayer() }
        }
        CommandGroup(replacing: .undoRedo) {
            Button(editor.undoLabel.map { L("取り消し: \($0)") } ?? L("取り消し")) { editor.undo() }
                .keyboardShortcut("z")
                .disabled(!editor.canUndo && editor.floating == nil)
            Button(editor.redoLabel.map { L("やり直し: \($0)") } ?? L("やり直し")) { editor.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!editor.canRedo)
            Button("やり直し") { editor.redo() }
                .keyboardShortcut("y")
                .disabled(!editor.canRedo)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("消去") { editor.clearSelectionContent() }
            Button("塗りつぶし（描画色）") { editor.fillSelection() }
                .keyboardShortcut(.delete, modifiers: [.option])
            Button("拡大・縮小・回転") { editor.selectTool(.transform) }
            .keyboardShortcut("t")
            Button("キャンバスサイズ...") { state.showCanvasSizeDialog() }
            Button("選択範囲でトリミング") {
                editor.cropToSelection()
                state.canvasView?.fitToWindow()
            }
            .disabled(editor.doc.selection == nil)
            Menu("画像を回転") {
                Button("右に 90° 回転") {
                    editor.rotateCanvas90(clockwise: true)
                    state.canvasView?.fitToWindow()
                }
                Button("左に 90° 回転") {
                    editor.rotateCanvas90(clockwise: false)
                    state.canvasView?.fitToWindow()
                }
            }
        }
        CommandMenu("選択範囲") {
            Button("すべてを選択") { editor.selectAll() }
                .keyboardShortcut("a")
            Button("選択を解除") { editor.deselect() }
                .keyboardShortcut("d")
            Button("選択範囲を反転") { editor.invertSelection() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            Divider()
            Button("書き出し範囲にする") { state.setPublishRectFromSelection() }
                .disabled(editor.doc.selection == nil)
        }
        CommandMenu("フィルター") {
            Button("色相・彩度・明度...") { state.openAdjustment(.hueSaturation) }
                .keyboardShortcut("u")
            Button("明るさ・コントラスト...") { state.openAdjustment(.brightnessContrast) }
            Divider()
            Button("輝度を透明度に変換") {
                if state.adjustmentKind != nil { state.closeAdjustment(commit: false) }
                editor.lumaToAlpha()
            }
        }
        CommandMenu("レイヤー") {
            Button("新規ラスターレイヤー") { editor.addLayer() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("新規レイヤーフォルダー") { editor.addFolder() }
            Button("新しいセル（今のコマ）") { editor.addCel() }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(!state.timelineOpen || state.mode == .rig)
            Button("フォルダーを作成してレイヤーを挿入") { editor.groupSelectedLayers() }
                .keyboardShortcut("g")
            Button("レイヤーを複製") { editor.duplicateSelectedLayers() }
                .keyboardShortcut("j")
            Button("下のレイヤーに結合") { editor.mergeDown() }
                .keyboardShortcut("e")
            Button("レイヤーを削除") { editor.deleteSelectedLayers() }
            // 動きを付ける操作は作品でだけ出す（一枚絵に見えない動きが付かないよう。docs/npic.md「一枚絵と作品の画面」）
            if state.isWork {
                Divider()
                Menu("おまかせで動かす") {
                    ForEach(MotionPreset.allCases, id: \.self) { p in
                        Button(p.displayName) { state.addMotion(p) }
                    }
                }
                .disabled(editor.activeLayerID == nil)
                Button("立体的に振り向かせる") { state.addTurn() }
                    .disabled(editor.activeLayerID == nil)
            }
            Divider()
            Button("下のレイヤーでクリッピング") {
                if let l = editor.doc.activeLayer {
                    let v = !l.clipping
                    editor.setTargetLayersProperty(label: L("クリッピング")) { $0.clipping = v }
                }
            }
            .keyboardShortcut("g", modifiers: [.command, .option])
            Button("透明ピクセルをロック") {
                if let l = editor.doc.activeLayer {
                    let v = !l.lockAlpha
                    editor.setTargetLayersProperty(label: L("透明ピクセルをロック")) { if !$0.isFolder { $0.lockAlpha = v } }
                }
            }
            Button("参照レイヤーに設定") {
                if let l = editor.doc.activeLayer {
                    let v = !l.isReference
                    editor.setTargetLayersProperty(label: L("参照レイヤー")) { $0.isReference = v }
                }
            }
            Divider()
            Button("レイヤーを上へ") { editor.moveActiveLayer(up: true) }
                .keyboardShortcut("]")
            Button("レイヤーを下へ") { editor.moveActiveLayer(up: false) }
                .keyboardShortcut("[")
        }
        CommandGroup(before: .toolbar) {
            Button("ズームイン") { state.canvasView?.zoomStep(true) }
                .keyboardShortcut("+")
            Button("ズームイン") { state.canvasView?.zoomStep(true) }
                .keyboardShortcut("=")
            Button("ズームアウト") { state.canvasView?.zoomStep(false) }
                .keyboardShortcut("-")
            Button("全体表示") { state.canvasView?.fitToWindow() }
                .keyboardShortcut("0")
            Button("100%") { state.canvasView?.setActualSize() }
                .keyboardShortcut("1")
            Button("回転をリセット") { state.canvasView?.resetRotation() }
            Divider()
            // 作品でだけ使える（一枚絵では出さない）
            if state.isWork {
                Toggle("リグモード", isOn: Binding(get: { state.mode == .rig }, set: { state.setMode($0 ? .rig : .draw) }))
                    .keyboardShortcut("t", modifiers: [.command, .option])
                Toggle("タイムラインを表示", isOn: Binding(get: { state.showsTimelineInDraw }, set: { state.showsTimelineInDraw = $0 }))
                    .keyboardShortcut("l", modifiers: [.command, .option])
                Divider()
                Button("前のページ") { state.showAdjacentPage(forward: false) }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                    .disabled(state.currentPageIndex == 0)
                Button("次のページ") { state.showAdjacentPage(forward: true) }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                    .disabled(state.currentPageIndex >= state.pageIDs.count - 1)
                Button("ページを足す") { state.addPage() }
                Button("ページを複製") { state.duplicatePage() }
            }
            Menu("パネル") {
                ForEach(PanelKind.allCases) { kind in
                    Toggle(kind.title, isOn: Binding(get: { state.panelLayout[kind].visible }, set: { state.panelLayout[kind].visible = $0 }))
                }
                Toggle("ステータスバー", isOn: Binding(get: { state.panelLayout.showsStatusBar }, set: { state.panelLayout.showsStatusBar = $0 }))
                Divider()
                SettingsLink { Text("並びを設定…") }
            }
            Divider()
            Button(editor.grid.visible ? L("グリッドを隠す") : L("グリッドを表示")) {
                editor.grid.visible.toggle()
                state.savePreferences()
                state.canvasView?.requestDisplay()
            }
            .keyboardShortcut("'")
            Divider()
        }
        // ウィンドウ ＞ 次のタブ・前のタブ（書類のタブを順に切り替える）
        CommandGroup(before: .windowList) {
            Button("次のタブを表示") { state.activateAdjacentDocument(forward: true) }
                .keyboardShortcut(.tab, modifiers: [.control])
                .disabled(state.documents.count < 2)
            Button("前のタブを表示") { state.activateAdjacentDocument(forward: false) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
                .disabled(state.documents.count < 2)
            Divider()
        }
    }
}

/// ファイル ＞ 最近使った項目を開く。末尾の「メニューを消去」で一覧を消す（確認はしない）
struct RecentFilesMenu: View {
    let state: AppState
    let entries: [RecentFiles.Entry]

    var body: some View {
        Menu("最近使った項目を開く") {
            ForEach(entries) { e in
                Button(title(e, in: entries)) { state.openRecentFile(e) }
                    .disabled(!e.isAvailable)
            }
            if !entries.isEmpty { Divider() }
            Button("メニューを消去") { state.clearRecentFiles() }
                .disabled(entries.isEmpty)
        }
    }

    /// 開けないものには印を付ける
    private func title(_ e: RecentFiles.Entry, in entries: [RecentFiles.Entry]) -> String {
        let t = RecentFiles.displayName(e, in: entries)
        return e.isAvailable ? t : L("\(t)（見つかりません）")
    }
}

#if DEBUG
/// 開発用: ファイル ＞ 最近使った項目を開く の中身を、ウィンドウの中に縦に並べて見せる（メニューを開かずにスクリーンショットを撮るため）。
/// デバッグビルドで `-debugRecentFilesPreview YES` を付けて起動したときだけ出る。リリースビルドには入らない
struct RecentFilesDebugPreview: View {
    let state: AppState
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: "debugRecentFilesPreview") }

    var body: some View {
        let entries = state.recentEntries
        VStack(alignment: .leading, spacing: 0) {
            Text("最近使った項目を開く").font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.vertical, 4)
            ForEach(entries) { e in
                let name = RecentFiles.displayName(e, in: entries)
                Text(e.isAvailable ? name : L("\(name)（見つかりません）"))
                    .foregroundStyle(e.isAvailable ? .primary : .tertiary)
                    .padding(.horizontal, 12).padding(.vertical, 3)
            }
            if !entries.isEmpty { Divider().padding(.vertical, 4) }
            Text("メニューを消去")
                .foregroundStyle(entries.isEmpty ? .tertiary : .primary)
                .padding(.horizontal, 12).padding(.vertical, 3)
        }
        .padding(.vertical, 6)
        .frame(width: 300, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .shadow(radius: 8)
    }
}
#endif

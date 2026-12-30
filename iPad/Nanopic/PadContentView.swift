import NanopicCore
import NanopicUI
import SwiftUI
import UniformTypeIdentifiers

struct PadContentView: View {
    let state: PadState
    @Bindable var editor: Editor
    @Environment(\.scenePhase) private var scenePhase

    @State private var showBrushes = false
    @State private var showBrushSettings = false
    /// 画面に出しっぱなしにしているパネル（カンマ区切り）
    @AppStorage("pad.pinnedPanels") private var pinnedRaw = ""
    /// 出しっぱなしのパネルをドラッグで動かした量
    @State private var panelOffsets: [PanelKind: CGSize] = [:]
    @State private var panelDrag: (kind: PanelKind, translation: CGSize)?
    @AppStorage("pad.colorPickerCollapsed") private var colorsCollapsed = false
    /// サイズ・不透明度のスライダーを右端に置く（持ち手をドラッグして左右の端に寄せる）
    @AppStorage("pad.slidersRight") private var slidersRight = false
    /// スライダーの上下の位置（画面の真ん中からのずれ）
    @AppStorage("pad.slidersY") private var slidersY: Double = 0
    @State private var slidersDrag: CGSize?
    /// 最後に使った選択ツール（Tool の rawValue）
    @AppStorage("pad.lastSelectionTool") private var lastSelectionToolRaw = Tool.lasso.rawValue
    /// ツールを切り替えたときに出す説明
    @State private var toolHint: Tool?
    @State private var toolHintToken: UUID?
    @State private var dropTargeted = false
    @State private var showLayers = false
    @State private var showColors = false
    @State private var showPages = false
    @State private var showNewDocument = false
    @State private var showPressureCurve = false
    @State private var importing: ImportKind?
    @State private var exportFile: ExportFile?
    @State private var exportType: UTType = .png
    @State private var showExporter = false
    /// 書き出しではなく「名前を付けて保存」として保存先を選んでいる
    @State private var savingAs = false
    /// 保存していない変更があるのに閉じようとしている書類（保存するか聞く）
    @State private var confirmClose: PadDocument?
    /// 作品の今のページを消してよいか聞いている
    @State private var confirmDeletePage = false

    enum ImportKind: Identifiable {
        case open, layer
        var id: Self { self }
    }

    /// state.editor は、タブを切り替えると変わる。画面は PadRootView が、そのとき表示している書類のエディターで作り直す
    init(state: PadState, editor: Editor) {
        self.state = state
        self.editor = editor
    }

    var body: some View {
        ZStack {
            CanvasRepresentable(state: state)
                .ignoresSafeArea()
            #if DEBUG
            if RecentFilesDebugPreview.isEnabled {
                RecentFilesDebugPreview(state: state)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.top, 70).padding(.leading, 16)
            }
            #endif
            floatingSliders
            VStack {
                Spacer()
                if let t = state.toast {
                    Text(t)
                        .font(.callout)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .transition(.opacity)
                        .padding(.bottom, 24)
                }
            }
            .allowsHitTesting(false)
            if let tool = toolHint {
                VStack {
                    toolHintView(tool)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    Spacer()
                }
                .allowsHitTesting(false)
            }
            // ページは作品のときだけ
            ForEach(PanelKind.allCases.filter { isPinned($0) && ($0 != .pages || state.activeDocument.book != nil) }) { kind in
                pinnedPanel(kind)
            }
            if editor.floating != nil {
                VStack {
                    Spacer()
                    transformBar.padding(.bottom, 70)
                }
            } else if editor.doc.selection != nil {
                // 選択範囲があるあいだは、移動・変形と解除のバーを出す
                VStack {
                    Spacer()
                    selectionBar.padding(.bottom, 70)
                }
                .transition(.opacity)
            }
            if dropTargeted {
                Rectangle()
                    .strokeBorder(Color.accentColor, lineWidth: 4)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: PadState.openableTypes, isTargeted: $dropTargeted) { providers in
            state.receiveDropped(providers) { url, scoped in
                // 新しいタブで開くので、いまの書類の変更は聞かなくてよい
                state.open(url: url)
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                toolbar
                PadDocumentTabBar(state: state, close: closeTab, showNewDocument: { showNewDocument = true })
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if state.timelineOpen {
                PadTimelineView(state: state, editor: editor)
            }
        }
        .sheet(isPresented: Binding(get: { state.movieExport != nil }, set: { if !$0 { state.movieExport?.cancel() } })) {
            if let p = state.movieExport { PadMovieExportSheet(progress: p) }
        }
        .sheet(isPresented: $showNewDocument) {
            NewDocumentSheet { w, h in state.newDocument(width: w, height: h) }
        }
        .sheet(isPresented: $showPressureCurve) {
            PressureCurveEditor(editor: editor, applied: state.pressureCurve, onApply: {
                state.pressureCurve = $0
                showPressureCurve = false
            }, onCancel: { showPressureCurve = false })
            .presentationSizing(.fitted)
            .interactiveDismissDisabled()
        }
        .fileImporter(isPresented: Binding(get: { importing != nil }, set: { if !$0 { importing = nil } }),
                      allowedContentTypes: importing == .layer ? [.png, .jpeg, .heic, .tiff, .gif] : PadState.openableTypes) { result in
            let kind = importing
            switch result {
            case let .success(url):
                if kind == .layer { state.importLayer(url: url) } else { state.open(url: url) }
            case let .failure(error):
                state.showFailure(L("開けませんでした"), error)
            }
        }
        .fileExporter(isPresented: $showExporter, document: exportFile, contentType: exportType,
                      defaultFilename: state.documentName) { result in
            switch result {
            case let .success(url):
                if savingAs { state.adoptSavedAs(url) } else { state.show(L("「\(url.lastPathComponent)」に書き出しました")) }
            case let .failure(error):
                // 保存先を選ばずに閉じたときは失敗ではない
                if (error as? CocoaError)?.code != .userCancelled {
                    state.showFailure(savingAs ? L("保存に失敗しました") : L("書き出しに失敗しました"), error)
                }
            }
            exportFile = nil
        }
        .confirmationDialog(confirmClose.map { L("「\($0.name)」の変更が保存されていません") } ?? "",
                            isPresented: Binding(get: { confirmClose != nil }, set: { if !$0 { confirmClose = nil } }),
                            titleVisibility: .visible, presenting: confirmClose) { doc in
            Button("保存してから閉じる") {
                if state.save(doc) { state.closeDocument(doc) }
            }
            Button("変更を破棄", role: .destructive) { state.closeDocument(doc) }
            Button("キャンセル", role: .cancel) {}
        }
        .confirmationDialog(L("\(state.currentPageIndex + 1) ページ目を削除しますか？"), isPresented: $confirmDeletePage,
                            titleVisibility: .visible) {
            Button("削除", role: .destructive) { if let id = editor.workPageID { state.deletePage(id) } }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("ページの削除は取り消せません。")
        }
        .alert(state.failure?.title ?? "", isPresented: Binding(get: { state.failure != nil }, set: { if !$0 { state.failure = nil } }),
               presenting: state.failure) { _ in
            Button("OK") { state.failure = nil }
        } message: { f in
            Text(f.message)
        }
        .onOpenURL { url in state.open(url: url) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background || phase == .inactive { state.autosave() }
            if phase == .active { state.refreshRecentFiles() }
        }
        .onChange(of: state.showColorPanelRequest) { _, _ in
            if !isPinned(.colors) { showColors = true }
        }
        .onChange(of: editor.tool) { _, tool in showToolHint(tool) }
        .onChange(of: editor.brushes) { _, _ in state.savePreferences() }
        .onChange(of: editor.erasers) { _, _ in state.savePreferences() }
        .onChange(of: editor.palette) { _, _ in state.savePreferences() }
    }

    /// タブを閉じる。保存していない変更があれば、そのタブに切り替えてから聞く
    private func closeTab(_ doc: PadDocument) {
        if doc.isDirty {
            state.activate(doc)
            confirmClose = doc
        } else {
            state.closeDocument(doc)
        }
    }

    private func export(_ type: UTType, saveAs: Bool = false) {
        savingAs = saveAs
        do {
            let data: Data
            if type == .psd {
                data = try state.psdData()
            } else {
                guard let d = state.pngData() else {
                    state.showFailure(L("書き出しに失敗しました"), CocoaError(.fileWriteUnknown))
                    return
                }
                data = d
            }
            exportType = type
            exportFile = ExportFile(data: data)
            showExporter = true
        } catch {
            state.showFailure(L("書き出しに失敗しました"), error)
        }
    }

    /// 動画にして、保存先を選んでもらう
    private func exportMovie(_ format: MovieFormat) {
        state.exportMovie(format) { url in
            do {
                exportFile = ExportFile(data: try Data(contentsOf: url))
                exportType = format.contentType
                savingAs = false
                showExporter = true
            } catch {
                state.showFailure(L("書き出しに失敗しました"), error)
            }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// キャンバスごと 90 度回す（用紙の向きを直す）。表示も回したあとの大きさに合わせる
    private func rotate(clockwise: Bool) {
        editor.rotateCanvas90(clockwise: clockwise)
        state.canvas?.fitToView()
    }

    /// 書類のメニュー ＞ 最近開いたファイル。末尾の「履歴をクリア」で一覧を消す（確認はしない）
    private var recentFilesMenu: some View {
        let entries = state.recentEntries
        return Menu {
            ForEach(entries) { e in
                Button {
                    if let url = state.recentFileURL(e) { state.open(url: url) }
                } label: {
                    if e.isAvailable {
                        Text(RecentFiles.displayName(e, in: entries))
                    } else {
                        Text("\(RecentFiles.displayName(e, in: entries))（見つかりません）")
                    }
                }
                .disabled(!e.isAvailable)
            }
            if !entries.isEmpty { Divider() }
            Button(role: .destructive) { state.clearRecentFiles() } label: { Label("履歴をクリア", systemImage: "trash") }
                .disabled(entries.isEmpty)
        } label: {
            Label("最近開いたファイル", systemImage: "clock")
        }
    }

    // MARK: - ツールバー

    private var toolbar: some View {
        HStack(spacing: 6) {
            Menu {
                Button { showNewDocument = true } label: { Label("新規…", systemImage: "doc.badge.plus") }
                    .keyboardShortcut("n")
                Button { importing = .open } label: { Label("開く…", systemImage: "folder") }
                    .keyboardShortcut("o")
                recentFilesMenu
                Button { closeTab(state.activeDocument) } label: { Label("閉じる", systemImage: "xmark.circle") }
                    .disabled(state.documents.count == 1 && state.activeDocument.isPristinePlaceholder)
                    .keyboardShortcut("w")
                Divider()
                Button { state.save() } label: { Label("保存", systemImage: "square.and.arrow.down") }
                    .keyboardShortcut("s")
                // 作品（パッケージ）は名前を付けて保存しない（書き出しは今のページの PSD）
                Button { export(.psd, saveAs: true) } label: { Label("名前を付けて保存…", systemImage: "square.and.arrow.down.on.square") }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(state.activeDocument.book != nil)
                Divider()
                if state.activeDocument.book == nil {
                    Button { state.makeWork() } label: { Label("作品にする", systemImage: "book.closed") }
                } else {
                    Menu {
                        Button { state.showAdjacentPage(forward: false) } label: { Label("前のページ", systemImage: "chevron.up") }
                            .disabled(state.currentPageIndex == 0)
                        Button { state.showAdjacentPage(forward: true) } label: { Label("次のページ", systemImage: "chevron.down") }
                            .disabled(state.currentPageIndex >= state.pageIDs.count - 1)
                        Divider()
                        Button { state.addPage() } label: { Label("ページを追加", systemImage: "plus.rectangle.portrait") }
                        Button { state.duplicatePage() } label: { Label("ページを複製", systemImage: "plus.rectangle.on.rectangle") }
                        Button(role: .destructive) { confirmDeletePage = true } label: { Label("このページを削除…", systemImage: "trash") }
                            .disabled(state.pageIDs.count <= 1)
                    } label: {
                        Label("ページ（\(state.currentPageIndex + 1) / \(state.pageIDs.count)）", systemImage: "book.pages")
                    }
                }
                Button { export(.psd) } label: { Label("PSD を書き出し…", systemImage: "square.and.arrow.up") }
                Button { export(.png) } label: { Label("PNG を書き出し…", systemImage: "photo") }
                if state.activeDocument.book != nil {
                    Menu {
                        ForEach(MovieFormat.padFormats, id: \.self) { f in
                            Button(f.displayName) { exportMovie(f) }
                        }
                    } label: {
                        Label("動画を書き出し", systemImage: "film")
                    }
                    .disabled(editor.timeline.isEmpty)
                }
                Divider()
                Menu {
                    Button { rotate(clockwise: true) } label: { Label("右に 90° 回転", systemImage: "rotate.right") }
                    Button { rotate(clockwise: false) } label: { Label("左に 90° 回転", systemImage: "rotate.left") }
                } label: {
                    Label("画像を回転", systemImage: "rotate.right")
                }
                Button { importing = .layer } label: { Label("画像をレイヤーとして読み込み…", systemImage: "photo.badge.plus") }
                Divider()
                Button { editor.fillSelection() } label: { Label("塗りつぶし（描画色）", systemImage: "drop.fill") }
                    .disabled(!editor.canPaintOnActiveLayer)
                Button { editor.lumaToAlpha() } label: { Label("輝度を透明度に変換", systemImage: "circle.lefthalf.filled") }
                    .disabled(!editor.canPaintOnActiveLayer)
                Divider()
                Toggle(isOn: Binding(get: { state.fingerDrawing }, set: { state.fingerDrawing = $0 })) {
                    Label("指で描く", systemImage: "hand.point.up.left")
                }
                Button { showPressureCurve = true } label: { Label("筆圧カーブ…", systemImage: "pencil.tip") }
                Toggle(isOn: Binding(get: { state.showsBrushCursor }, set: { state.showsBrushCursor = $0 })) {
                    Label("ブラシの大きさの円を表示", systemImage: "circle.dashed")
                }
                Toggle(isOn: Binding(get: { state.autosaveEnabled }, set: { state.autosaveEnabled = $0 })) {
                    Label("アプリを離れるときに自動保存", systemImage: "clock.arrow.circlepath")
                }
                Toggle(isOn: Binding(get: { state.syncEnabled }, set: { state.setSyncEnabled($0) })) {
                    Label("ブラシとパレットを iCloud で同期", systemImage: "icloud")
                }
            } label: {
                Image(systemName: "doc")
                    .frame(width: 40, height: 40)
            }

            barButton("arrow.uturn.backward", disabled: editor.undoLabel == nil) { editor.undo() }
                .keyboardShortcut("z")
            barButton("arrow.uturn.forward", disabled: editor.redoLabel == nil) { editor.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])

            Spacer(minLength: 8)

            Button {
                state.canvas?.fitToView()
            } label: {
                VStack(spacing: 0) {
                    Text(state.documentName + (state.activeDocument.isDirty ? " •" : ""))
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(String(format: "%.0f%%", state.zoom * 100) + (abs(state.rotationDegrees) > 0.5 ? String(format: "  %.0f°", state.rotationDegrees) : ""))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .keyboardShortcut("0")

            Spacer(minLength: 8)

            toolButton(.brush, "b")
            toolButton(.eraser, "e")
            toolButton(.fill, "g")
            toolButton(.lassoFill, "l")
            toolButton(.lassoErase, "k")
            toolButton(.text, "y")
            selectionMenu
            toolButton(.eyedropper, "i")

            Divider().frame(height: 24).padding(.horizontal, 4)

            barButton("square.grid.2x2", selected: showBrushes || isPinned(.brushes)) { toggle(.brushes, $showBrushes) }
                .accessibilityLabel("ブラシの種類")
                .popover(isPresented: $showBrushes) { popoverPanel(.brushes, $showBrushes) }
            barButton("slider.horizontal.3", selected: showBrushSettings || isPinned(.brushSettings)) { toggle(.brushSettings, $showBrushSettings) }
                .accessibilityLabel("ブラシの詳細設定")
                .popover(isPresented: $showBrushSettings) { popoverPanel(.brushSettings, $showBrushSettings) }
            if state.activeDocument.book != nil {
                barButton("book.pages", selected: showPages || isPinned(.pages)) { toggle(.pages, $showPages) }
                    .accessibilityLabel("ページ")
                    .popover(isPresented: $showPages) { popoverPanel(.pages, $showPages) }
                barButton("film", selected: state.timelineOpen) { state.setShowsTimeline(!state.showsTimeline) }
                    .accessibilityLabel("タイムライン")
            }
            // タイムラインを出している間、「,」「.」で前後のコマへ（Mac と同じ）
            if state.timelineOpen {
                Button("") { state.stepFrame(-1) }
                    .keyboardShortcut(",", modifiers: [])
                    .frame(width: 0, height: 0)
                    .opacity(0)
                Button("") { state.stepFrame(1) }
                    .keyboardShortcut(".", modifiers: [])
                    .frame(width: 0, height: 0)
                    .opacity(0)
            }
            barButton("square.3.layers.3d", selected: showLayers || isPinned(.layers)) { toggle(.layers, $showLayers) }
                .accessibilityLabel("レイヤー")
                .popover(isPresented: $showLayers) { popoverPanel(.layers, $showLayers) }
            Button { toggle(.colors, $showColors) } label: {
                Circle()
                    .fill(editor.mainColor.swiftUIColor)
                    .overlay(Circle().stroke(Color.primary.opacity(0.4), lineWidth: 1))
                    .frame(width: 30, height: 30)
                    .frame(width: 40, height: 40)
            }
            .accessibilityLabel("色")
            .popover(isPresented: $showColors) { popoverPanel(.colors, $showColors) }
            Button("") { editor.swapColors() }
                .keyboardShortcut("x", modifiers: [])
                .frame(width: 0, height: 0)
                .opacity(0)
            // 移動・変形はツールバーから外し、選択範囲のバーに置いた。キーボードではいつでも選べる
            Button("") { editor.selectTool(.move) }
                .keyboardShortcut("v", modifiers: [])
                .frame(width: 0, height: 0)
                .opacity(0)
            Button("") { editor.selectTool(.transform) }
                .keyboardShortcut("t", modifiers: [])
                .frame(width: 0, height: 0)
                .opacity(0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.bar)
    }

    // MARK: - サイズ・不透明度のスライダー（浮かせて、左右の端に寄せる）

    private var floatingSliders: some View {
        GeometryReader { geo in
            let drag = slidersDrag ?? .zero
            // 上下ははみ出さないよう、真ん中から (高さ - スライダーの高さ) / 2 までに抑える
            let limit = max(0, (geo.size.height - SideSliders.height) / 2 - 8)
            let y = min(max(slidersY + drag.height, -limit), limit)
            SideSliders(editor: editor,
                        onDrag: { slidersDrag = $0 },
                        onDragEnd: { t, location in
                            slidersRight = location.x > geo.frame(in: .global).midX
                            slidersY = min(max(slidersY + t.height, -limit), limit)
                            slidersDrag = nil
                        })
                .offset(x: drag.width, y: y)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: slidersRight ? .trailing : .leading)
                .animation(.easeOut(duration: 0.2), value: slidersRight)
        }
    }

    // MARK: - ツールの説明

    private static func hint(for tool: Tool) -> String {
        switch tool {
        case .brush: return L("描く")
        case .eraser: return L("消す")
        case .fill: return L("タップした所と同じ色の範囲を塗る")
        case .lassoFill: return L("囲んだ範囲を描画色で塗る")
        case .lassoErase: return L("囲んだ範囲を消す")
        case .selectRect: return L("四角く選ぶ")
        case .selectEllipse: return L("丸く選ぶ")
        case .lasso: return L("囲んで選ぶ")
        case .wand: return L("タップした所と同じ色の範囲を選ぶ")
        case .move: return L("レイヤーや選択範囲を動かす")
        case .transform: return L("角で拡大・縮小、枠の外で回転")
        case .eyedropper: return L("タップした所の色を取る")
        case .hand: return L("表示を動かす")
        case .zoom: return L("表示を拡大・縮小する")
        case .text: return L("タップした所に文字を入れる")
        }
    }

    private func toolHintView(_ tool: Tool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: tool.symbol)
                .font(.system(size: 17))
            VStack(alignment: .leading, spacing: 1) {
                Text(tool.displayName).font(.subheadline.weight(.semibold))
                Text(Self.hint(for: tool)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    }

    private func showToolHint(_ tool: Tool) {
        let token = UUID()
        toolHintToken = token
        withAnimation(.easeOut(duration: 0.2)) { toolHint = tool }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            guard toolHintToken == token else { return }
            withAnimation(.easeIn(duration: 0.25)) { toolHint = nil }
        }
    }

    // MARK: - パネル（ポップオーバーと出しっぱなし）

    private func isPinned(_ kind: PanelKind) -> Bool {
        pinnedRaw.split(separator: ",").contains { $0 == kind.rawValue }
    }

    private func setPinned(_ kind: PanelKind, _ on: Bool) {
        var set = pinnedRaw.split(separator: ",").map(String.init).filter { $0 != kind.rawValue }
        if on { set.append(kind.rawValue) }
        withAnimation(.easeOut(duration: 0.2)) { pinnedRaw = set.joined(separator: ",") }
    }

    /// ツールバーのボタン: 出しっぱなしならしまう、そうでなければポップオーバーを開け閉めする
    private func toggle(_ kind: PanelKind, _ shown: Binding<Bool>) {
        if isPinned(kind) { setPinned(kind, false) } else { shown.wrappedValue.toggle() }
    }

    private func title(_ kind: PanelKind) -> String {
        switch kind {
        case .brushes: return editor.tool == .eraser ? L("消しゴム") : L("ブラシ")
        case .brushSettings: return LName(editor.currentBrush.name)
        case .layers: return L("レイヤー")
        case .colors: return L("色")
        case .pages: return L("ページ")
        }
    }

    @ViewBuilder
    private func panelContent(_ kind: PanelKind, pinned: Bool) -> some View {
        switch kind {
        case .brushes:
            BrushPresetPanel(state: state, editor: editor) {
                showBrushes = false
                guard !isPinned(.brushSettings) else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showBrushSettings = true }
            }
        case .brushSettings:
            BrushSettingsPanel(state: state, editor: editor)
        case .layers:
            LayerPanel(state: state, editor: editor)
        case .pages:
            if let book = state.activeDocument.book {
                PagePanel(state: state, book: book, current: editor.workPageID)
            }
        case .colors:
            ColorPanel(editor: editor, pinned: pinned, collapsed: pinned && colorsCollapsed)
        }
    }

    private func accessory(_ kind: PanelKind, pinned: Bool) -> AnyView? {
        guard kind == .colors, pinned else { return nil }
        return AnyView(Button {
            withAnimation { colorsCollapsed.toggle() }
        } label: {
            Image(systemName: colorsCollapsed ? "chevron.down" : "chevron.up")
                .frame(width: 30, height: 30)
        }
        .accessibilityLabel(colorsCollapsed ? L("色の選択を開く") : L("パレットだけにする")))
    }

    private func popoverPanel(_ kind: PanelKind, _ shown: Binding<Bool>) -> some View {
        PanelChrome(title: title(kind), pinned: false, onPin: {
            shown.wrappedValue = false
            setPinned(kind, true)
        }) {
            panelContent(kind, pinned: false)
        }
        .frame(width: kind.width, height: kind == .colors ? nil : (kind == .brushes || kind == .pages ? 480 : 580))
    }

    private func pinnedPanel(_ kind: PanelKind) -> some View {
        let base = panelOffsets[kind] ?? kind.defaultOffset
        let drag = panelDrag?.kind == kind ? panelDrag!.translation : .zero
        return PanelChrome(title: title(kind), pinned: true, accessory: accessory(kind, pinned: true),
                           onPin: { setPinned(kind, false) },
                           onDrag: { panelDrag = (kind, $0) },
                           onDragEnd: { t in
                               panelOffsets[kind] = CGSize(width: base.width + t.width, height: base.height + t.height)
                               panelDrag = nil
                           }) {
            panelContent(kind, pinned: true)
        }
        .frame(width: kind.width, height: kind.pinnedHeight)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.15), radius: 10, y: 3)
        .offset(x: base.width + drag.width, y: base.height + drag.height)
        .padding(.top, 8)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: kind.leading ? .topLeading : .topTrailing)
        .transition(.opacity)
    }

    private func barButton(_ symbol: String, selected: Bool = false, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18))
                .frame(width: 40, height: 40)
                .background(selected ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .disabled(disabled)
    }

    private static let selectionTools: [Tool] = [.lasso, .selectRect, .selectEllipse, .wand]

    /// 最後に使った選択ツール（選択ボタンを 1 回タップしたときに持ち替える。再起動しても覚えておく）
    private var lastSelectionTool: Tool {
        Tool(rawValue: lastSelectionToolRaw).flatMap { Self.selectionTools.contains($0) ? $0 : nil } ?? .lasso
    }

    /// 選択ツールのボタン。タップで最後に使った選択ツールに持ち替え、長押しで種類と選択の操作のメニューを出す
    private var selectionMenu: some View {
        let active = Self.selectionTools.contains(editor.tool)
        let shown = active ? editor.tool : lastSelectionTool
        return Menu {
            Picker(L("選択ツール"), selection: Binding(get: { shown }, set: { editor.selectTool($0) })) {
                ForEach(Self.selectionTools, id: \.self) { tool in
                    Label(tool.displayName, systemImage: tool.symbol).tag(tool)
                }
            }
            .pickerStyle(.inline)
            Divider()
            Picker("組み合わせ", selection: Binding(get: { state.selectionOp }, set: { state.selectionOp = $0 })) {
                Text("新しく選ぶ").tag(SelectionOp.replace)
                Text("追加").tag(SelectionOp.add)
                Text("削除").tag(SelectionOp.subtract)
                Text("共通部分").tag(SelectionOp.intersect)
            }
            Divider()
            Button("すべて選択") { editor.selectAll() }
            Button("選択を解除") { editor.deselect() }
                .disabled(editor.doc.selection == nil)
            Button("選択範囲を反転") { editor.invertSelection() }
                .disabled(editor.doc.selection == nil)
            Button("選択範囲の中を消す", role: .destructive) { editor.clearSelectionContent() }
                .disabled(editor.doc.selection == nil)
        } label: {
            Image(systemName: shown.symbol)
                .font(.system(size: 18))
                .frame(width: 40, height: 40)
                .foregroundStyle(active ? Color.white : Color.primary)
                .background(active ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 8))
                // 長押しでメニューが出ることの印（右下の小さな三角）
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "arrowtriangle.down.fill")
                        .font(.system(size: 6))
                        .foregroundStyle(active ? Color.white.opacity(0.85) : Color.secondary)
                        .padding(4)
                }
        } primaryAction: {
            editor.selectTool(lastSelectionTool)
        }
        .menuIndicator(.hidden)
        .onAppear { rememberSelectionTool(editor.tool) }
        .onChange(of: editor.tool) { _, tool in rememberSelectionTool(tool) }
        .accessibilityLabel(shown.displayName)
        .accessibilityHint(L("長押しで選択ツールの種類と選択範囲の操作を選ぶ"))
    }

    private func rememberSelectionTool(_ tool: Tool) {
        if Self.selectionTools.contains(tool), tool.rawValue != lastSelectionToolRaw {
            lastSelectionToolRaw = tool.rawValue
        }
    }

    /// 選択範囲があるあいだに出すバー: 移動・変形ツールと選択の解除
    private var selectionBar: some View {
        HStack(spacing: 4) {
            selectionBarTool(.move)
            selectionBarTool(.transform)
            Divider().frame(height: 22).padding(.horizontal, 6)
            Button { editor.deselect() } label: {
                Label("選択を解除", systemImage: "xmark.circle")
                    .padding(.horizontal, 8)
                    .frame(height: 40)
            }
            .keyboardShortcut("d")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: Capsule())
    }

    private func selectionBarTool(_ tool: Tool) -> some View {
        Button { editor.selectTool(tool) } label: {
            Image(systemName: tool.symbol)
                .font(.system(size: 18))
                .frame(width: 40, height: 40)
                .foregroundStyle(editor.tool == tool ? Color.white : Color.primary)
                .background(editor.tool == tool ? Color.accentColor : .clear, in: Circle())
        }
        .accessibilityLabel(tool.displayName)
    }

    /// 移動・変形の途中に出す、確定・取り消しのバー
    private var transformBar: some View {
        HStack(spacing: 18) {
            Button { flipFloating(x: true) } label: { Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right") }
                .accessibilityLabel("左右反転")
            Button { flipFloating(x: false) } label: { Image(systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down") }
                .accessibilityLabel("上下反転")
            Divider().frame(height: 22)
            Button("キャンセル") { editor.cancelTransform() }
            Button("確定") { editor.commitTransform() }
                .fontWeight(.semibold)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
    }

    private func flipFloating(x: Bool) {
        guard let f = editor.floating else { return }
        editor.recordTransformStep()
        var p = f.params
        if x { p.sx = -p.sx } else { p.sy = -p.sy }
        editor.updateTransform(p)
    }

    private func toolButton(_ tool: Tool, _ key: KeyEquivalent) -> some View {
        Button {
            editor.selectTool(tool)
        } label: {
            Image(systemName: tool.symbol)
                .font(.system(size: 18))
                .frame(width: 40, height: 40)
                .foregroundStyle(editor.tool == tool ? Color.white : Color.primary)
                .background(editor.tool == tool ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .keyboardShortcut(key, modifiers: [])
        .accessibilityLabel(tool.displayName)
    }
}

// MARK: - 端のスライダー（サイズ・不透明度。左右どちらの端にも寄せられる）

struct SideSliders: View {
    @Bindable var editor: Editor
    /// 持ち手のドラッグ（動かした量）
    var onDrag: (CGSize) -> Void = { _ in }
    /// 離したとき（動かした量と、画面での指の位置）
    var onDragEnd: (CGSize, CGPoint) -> Void = { _, _ in }

    /// 全体のおおよその高さ（上下の位置をはみ出さないよう抑えるのに使う）
    static let height: CGFloat = 520

    var body: some View {
        VStack(spacing: 18) {
            // 持ち手: ドラッグして動かす。左右は離したときに近いほうの端へ寄せる
            Image(systemName: "line.3.horizontal")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 40, height: 22)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { onDrag($0.translation) }
                    .onEnded { onDragEnd($0.translation, $0.location) })
                .accessibilityLabel("ドラッグして動かす")
                .padding(.bottom, -10)
            sliders
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    /// ブラシ・消しゴムのときだけ使える（持ち手はいつでも動かせる）
    private var sliders: some View {
        VStack(spacing: 18) {
            VerticalSlider(value: Binding(get: { log(max(Double(editor.currentBrush.size), 0.5)) },
                                          set: { editor.setBrushSize(Float((exp($0) * 10).rounded() / 10)) }),
                           range: log(0.5)...log(500),
                           label: editor.currentBrush.size < 10 ? String(format: "%.1f", editor.currentBrush.size) : String(format: "%.0f", editor.currentBrush.size))
                .frame(height: 220)
            VerticalSlider(value: Binding(get: { Double(editor.currentBrush.opacity) },
                                          set: { var b = editor.currentBrush; b.opacity = Float($0); editor.currentBrush = b }),
                           range: 0.01...1,
                           label: String(format: "%.0f%%", editor.currentBrush.opacity * 100))
                .frame(height: 160)
        }
        .opacity([.brush, .eraser].contains(editor.tool) ? 1 : 0.4)
        .disabled(![.brush, .eraser].contains(editor.tool))
    }
}

/// 縦向きのスライダー（指でもペンでも動かしやすいよう太めにする）
struct VerticalSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var label: String
    @State private var dragStart: Double?

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let h = geo.size.height
                let t = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
                ZStack(alignment: .bottom) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule().fill(Color.accentColor.opacity(0.7))
                        .frame(height: max(14, h * t))
                }
                .frame(width: 14)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        // 触った位置に飛ばず、動かした分だけ変える（細かく合わせやすい）
                        let start = dragStart ?? value
                        if dragStart == nil { dragStart = value }
                        let d = -Double(g.translation.height) / Double(h) * (range.upperBound - range.lowerBound)
                        value = min(max(start + d, range.lowerBound), range.upperBound)
                    }
                    .onEnded { _ in dragStart = nil })
            }
            Text(label)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 40)
        }
        .frame(width: 40)
    }
}

// MARK: - 新規作成

/// 上のバーの下に並ぶ書類のタブ。後ろの＋で新しい書類を作る
struct PadDocumentTabBar: View {
    let state: PadState
    let close: (PadDocument) -> Void
    let showNewDocument: () -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(state.documents) { doc in
                        tab(doc).id(doc.id)
                        Divider().frame(height: 18)
                    }
                    newButton
                }
            }
            .onChange(of: state.activeDocument.id) { _, id in
                withAnimation { proxy.scrollTo(id) }
            }
        }
        .frame(height: 40)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func tab(_ doc: PadDocument) -> some View {
        let active = doc === state.activeDocument
        return HStack(spacing: 6) {
            Text(doc.name)
                .lineLimit(1)
                .truncationMode(.middle)
            if doc.isDirty {
                Circle().frame(width: 7, height: 7).foregroundStyle(.secondary)
                    .accessibilityLabel("保存していない変更があります")
            }
            // 指で押しやすいよう、閉じるボタンはいつも出す
            Button { close(doc) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("タブを閉じる")
        }
        .font(.subheadline)
        .foregroundStyle(active ? .primary : .secondary)
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .frame(minWidth: 110, maxWidth: 240, maxHeight: .infinity)
        .background(active ? Color.primary.opacity(0.1) : Color.clear)
        .overlay(alignment: .bottom) {
            if active { Rectangle().fill(Color.accentColor).frame(height: 2) }
        }
        .contentShape(Rectangle())
        .onTapGesture { state.activate(doc) }
    }

    /// ＋: 押すと前回と同じサイズですぐ作る。長押しでサイズを選ぶ
    private var newButton: some View {
        Menu {
            ForEach(NewDocumentSheet.presets, id: \.0) { p in
                Button("\(p.0)  \(p.1) × \(p.2)") { state.newDocument(width: p.1, height: p.2) }
            }
            Divider()
            Button { showNewDocument() } label: { Label("サイズを指定…", systemImage: "slider.horizontal.3") }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 16, weight: .medium))
                .frame(width: 44, height: 40)
                .contentShape(Rectangle())
        } primaryAction: {
            let s = PadState.lastNewDocumentSize
            state.newDocument(width: s.width, height: s.height)
        }
        .accessibilityLabel("新規キャンバス")
    }
}

struct NewDocumentSheet: View {
    var onCreate: (Int, Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var width = PadState.lastNewDocumentSize.width
    @State private var height = PadState.lastNewDocumentSize.height

    static let presets: [(String, Int, Int)] = [
        (L("正方形 2048"), 2048, 2048),
        (L("フル HD（横）"), 1920, 1080),
        (L("フル HD（縦）"), 1080, 1920),
        (L("4K（横）"), 3840, 2160),
        ("A4 350dpi", 2894, 4093),
        ("B5 350dpi", 2508, 3541),
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("プリセット") {
                    ForEach(Self.presets, id: \.0) { p in
                        Button {
                            width = p.1
                            height = p.2
                        } label: {
                            HStack {
                                Text(p.0).foregroundStyle(Color.primary)
                                Spacer()
                                Text("\(p.1) × \(p.2)").foregroundStyle(.secondary).monospacedDigit()
                                if width == p.1 && height == p.2 { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
                Section("サイズ（px）") {
                    Stepper(value: $width, in: 16...8000, step: 16) {
                        HStack { Text("幅"); Spacer(); TextField("幅", value: $width, format: .number).multilineTextAlignment(.trailing).keyboardType(.numberPad).frame(width: 100) }
                    }
                    Stepper(value: $height, in: 16...8000, step: 16) {
                        HStack { Text("高さ"); Spacer(); TextField("高さ", value: $height, format: .number).multilineTextAlignment(.trailing).keyboardType(.numberPad).frame(width: 100) }
                    }
                }
            }
            .navigationTitle("新規キャンバス")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("作成") {
                        onCreate(min(max(width, 1), 8000), min(max(height, 1), 8000))
                        dismiss()
                    }
                }
            }
        }
    }
}

#if DEBUG
/// 開発用: 書類のメニュー ＞ 最近開いたファイル の中身を、画面に縦に並べて見せる（メニューを開かずにスクリーンショットを撮るため）。
/// デバッグビルドで `-debugRecentFilesPreview YES` を付けて起動したときだけ出る。リリースビルドには入らない
struct RecentFilesDebugPreview: View {
    let state: PadState
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: "debugRecentFilesPreview") }

    var body: some View {
        let entries = state.recentEntries
        VStack(alignment: .leading, spacing: 0) {
            Label("最近開いたファイル", systemImage: "clock").font(.footnote).foregroundStyle(.secondary)
                .padding(.horizontal, 16).padding(.vertical, 8)
            Divider()
            ForEach(entries) { e in
                let name = RecentFiles.displayName(e, in: entries)
                Text(e.isAvailable ? name : "\(name)（見つかりません）")
                    .foregroundStyle(e.isAvailable ? .primary : .tertiary)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                Divider()
            }
            Label("履歴をクリア", systemImage: "trash")
                .foregroundStyle(entries.isEmpty ? Color.secondary : Color.red)
                .padding(.horizontal, 16).padding(.vertical, 11)
        }
        .frame(width: 320, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .shadow(radius: 10)
    }
}
#endif

import AppKit
import NanopicCore

// 作品のページ（docs/npic.md）。1 ページ = 1 Editor で、書類（タブ）の作品が列を持つ。
// ページの切り替えはタブの切り替えと同じく、今の Editor を外して次の Editor をつなぐ。表示の位置はそのまま。
extension AppState {
    /// 今の書類のページの列（作品でなければ今の 1 枚だけ）
    var pageIDs: [UUID] { activeDocument.book?.pageIDs ?? [] }

    /// 今のページの位置（0 から）。作品でなければ 0
    var currentPageIndex: Int {
        guard let id = editor.workPageID else { return 0 }
        return pageIDs.firstIndex(of: id) ?? 0
    }

    /// ページに切り替える
    func showPage(_ id: UUID) throws {
        let session = activeDocument
        guard let book = session.book, id != editor.workPageID else { return }
        let next = try book.editor(id)
        let old = editor
        // 離れるページのサムネイルは、次に一覧に出すとき今の絵で作り直す
        if let oldID = old.workPageID { pageThumbCache[oldID] = nil }
        detachEditor()
        session.editor = next
        attach(next, from: old)
    }

    /// ページパネルでページを押した
    func showPageFromPanel(_ id: UUID) {
        tryPageAction { try showPage(id) }
    }

    /// ページのサムネイル。読み込んであるページは合成して縮める（描いている間は 1.5 秒に 1 回まで作り直す）。
    /// 読み込んでいないページは、作品の中に保存したサムネイルを使う
    func pageThumbnail(_ id: UUID) -> NSImage? {
        guard let book = activeDocument.book else { return nil }
        let cached = pageThumbCache[id]
        if let e = book.loadedEditor(id) {
            if let c = cached, c.revision == e.revision { return c.image }
            if let c = cached, c.revision >= 0, Date().timeIntervalSince(c.time) < 1.5 {
                // 描いている間は作り直しを間引く。間引いた分は少しあとで描き直させる
                if !pageThumbRefreshPending {
                    pageThumbRefreshPending = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
                        self?.pageThumbRefreshPending = false
                        self?.pageThumbTick += 1
                    }
                }
                return c.image
            }
            guard let cg = e.pageThumbnail() else { return cached?.image }
            let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            pageThumbCache[id] = (e.revision, Date(), img)
            return img
        }
        if let c = cached { return c.image }
        guard let url = book.savedThumbnailURL(id), let img = NSImage(contentsOf: url) else { return nil }
        pageThumbCache[id] = (-1, Date(), img)
        return img
    }

    /// 前後のページへ
    func showAdjacentPage(forward: Bool) {
        let ids = pageIDs
        guard ids.count > 1 else { return }
        let i = currentPageIndex + (forward ? 1 : -1)
        guard ids.indices.contains(i) else { return }
        tryPageAction { try showPage(ids[i]) }
    }

    /// 書類を作品にする（まだなら）。保存するときは作品（.npic）になる。画面からは「作品にする」（makeWork）を通す
    @discardableResult
    func ensureBook() -> WorkBook {
        if let b = activeDocument.book { return b }
        let b = WorkBook(editor: editor)
        activeDocument.book = b
        return b
    }

    /// ファイル > 作品にする。タイムライン・リグ・ページの UI が出る。保存は .npic になり、元の PSD は残る
    func makeWork() {
        guard !isWork else { return }
        ensureBook()
        editor.timelineOpen = timelineOpen
        flashStatus(L("作品にしました。タイムライン・リグ・ページが使えます。保存すると .npic になります"))
    }

    /// 今のページの次に白紙のページを足し、そこへ切り替える（大きさは今のページと同じ）
    func addPage() {
        guard let book = activeDocument.book else { return }
        let id = book.addPage(after: editor.workPageID, width: editor.doc.width, height: editor.doc.height)
        tryPageAction { try showPage(id) }
    }

    /// 今のページを複製して次に置き、そこへ切り替える
    func duplicatePage() {
        guard let book = activeDocument.book, let current = editor.workPageID else { return }
        tryPageAction { try showPage(try book.duplicatePage(current)) }
    }

    /// ページを消す（確かめてから。取り消せない）。最後の 1 ページは消せない
    func deletePage(_ id: UUID, confirm: Bool = true) {
        guard let book = activeDocument.book, book.pageIDs.count > 1, let i = book.pageIDs.firstIndex(of: id) else { return }
        if confirm {
            let alert = NSAlert()
            alert.messageText = L("\(i + 1) ページ目を削除しますか？")
            alert.informativeText = L("ページの削除は取り消せません。")
            alert.addButton(withTitle: L("削除"))
            alert.addButton(withTitle: L("キャンセル"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        if id == editor.workPageID {
            let next = book.pageIDs[i + 1 < book.pageIDs.count ? i + 1 : i - 1]
            tryPageAction { try showPage(next) }
            guard editor.workPageID != id else { return }
        }
        book.deletePage(id)
    }

    /// ページを動かす（index は動かしたあとの位置）
    func movePage(_ id: UUID, to index: Int) {
        activeDocument.book?.movePage(id, to: index)
    }

    private func tryPageAction(_ body: () throws -> Void) {
        do {
            try body()
        } catch {
            showError(L("ページを開けませんでした: \(String(describing: error))"))
        }
    }
}

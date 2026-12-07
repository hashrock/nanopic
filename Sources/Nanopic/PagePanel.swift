import AppKit
import NanopicCore
import SwiftUI

/// ページパネル: 作品のページのサムネイルを縦に並べる細い列（docs/npic.md「複数ページ」）。作品でだけ出す。
/// クリックで切り替え、ドラッグで並べ替え、右クリックで複製・削除。下のボタンで足す・複製する
struct PagePanel: View {
    let state: AppState
    let book: WorkBook
    /// 今のページ（ページを切り替えると変わる）
    let current: UUID?

    static let width: CGFloat = 92

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(book.pageIDs.enumerated()), id: \.element) { i, id in
                            PageCell(state: state, book: book, id: id, number: i + 1, isCurrent: id == current)
                                .id(id)
                        }
                    }
                    .padding(6)
                }
                .onChange(of: current) { _, id in
                    if let id { withAnimation { proxy.scrollTo(id) } }
                }
            }
            Divider()
            HStack(spacing: 10) {
                Button { state.addPage() } label: { Image(systemName: "plus") }
                    .help("ページを足す")
                Button { state.duplicatePage() } label: { Image(systemName: "plus.square.on.square") }
                    .help("ページを複製")
            }
            .buttonStyle(.borderless)
            .padding(6)
        }
        .frame(width: Self.width)
    }
}

private struct PageCell: View {
    let state: AppState
    let book: WorkBook
    let id: UUID
    let number: Int
    let isCurrent: Bool
    @State private var dropTarget = false

    var body: some View {
        // 読み込んであるページは、描くたびに版が上がる（サムネイルを作り直すきっかけ）
        let _ = book.loadedEditor(id)?.revision
        let _ = state.pageThumbTick
        VStack(spacing: 2) {
            Group {
                if let img = state.pageThumbnail(id) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Rectangle().fill(Color.secondary.opacity(0.15)).aspectRatio(1 / 1.41, contentMode: .fit)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: 96)
            .overlay(Rectangle().stroke(isCurrent ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: isCurrent ? 2 : 1))
            Text("\(number)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(isCurrent ? .primary : .secondary)
        }
        .padding(2)
        .background(dropTarget ? Color.accentColor.opacity(0.15) : .clear)
        .contentShape(Rectangle())
        .onTapGesture { state.showPageFromPanel(id) }
        .draggable(id.uuidString)
        .dropDestination(for: String.self) { items, _ in
            guard let s = items.first, let dragged = UUID(uuidString: s), dragged != id,
                  let to = book.pageIDs.firstIndex(of: id) else { return false }
            state.movePage(dragged, to: to)
            return true
        } isTargeted: { dropTarget = $0 }
        .contextMenu {
            Button("複製") {
                state.showPageFromPanel(id)
                state.duplicatePage()
            }
            Button("削除...") { state.deletePage(id) }
                .disabled(book.pageIDs.count <= 1)
        }
    }
}

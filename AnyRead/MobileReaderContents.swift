#if os(iOS)
import SwiftUI

struct MobileReaderContents: View {
    enum Tab: String, CaseIterable, Identifiable {
        case chapters = "章节"
        case bookmarks = "书签"
        case search = "搜索"
        var id: Self { self }
    }

    let document: TextDocument
    let offset: Int
    let bookmarks: [Bookmark]
    @Binding var query: String
    let theme: ReaderTheme
    let onJump: (Int, Int) -> Void
    let onRemove: (Bookmark) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var searchFocused: Bool
    @State private var tab: Tab
    @State private var matches: [TextMatch] = []
    @State private var searching = false

    init(document: TextDocument, offset: Int, bookmarks: [Bookmark], query: Binding<String>,
         initialTab: Tab, theme: ReaderTheme, onJump: @escaping (Int, Int) -> Void,
         onRemove: @escaping (Bookmark) -> Void) {
        self.document = document
        self.offset = offset
        self.bookmarks = bookmarks
        self._query = query
        self.theme = theme
        self.onJump = onJump
        self.onRemove = onRemove
        self._tab = State(initialValue: initialTab)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("阅读导航", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)

                switch tab {
                case .chapters:
                    chapters
                case .bookmarks:
                    bookmarkList
                case .search:
                    searchResults
                }
            }
            .navigationTitle("书内导航")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .tint(theme.accent)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task(id: query) { await search() }
    }

    private var chapters: some View {
        let active = document.chapter(at: offset).id
        return ScrollViewReader { proxy in
            List(document.chapters) { chapter in
                row(chapter.title, offset: chapter.id, active: chapter.id == active) {
                    onJump(chapter.id, 0)
                }
                .id(chapter.id)
            }
            .listStyle(.plain)
            .onAppear { proxy.scrollTo(active, anchor: .center) }
        }
    }

    private var bookmarkList: some View {
        Group {
            if bookmarks.isEmpty {
                ContentUnavailableView("没有书签", systemImage: "bookmark",
                                       description: Text("在阅读工具栏点「加书签」，就能回到这一处。"))
            } else {
                List(bookmarks) { bookmark in
                    row(document.chapter(at: bookmark.offset).title, excerpt: bookmark.excerpt,
                        offset: bookmark.offset, active: bookmark.offset == offset) {
                        onJump(bookmark.offset, 0)
                    }
                    .swipeActions {
                        Button("移除", role: .destructive) { onRemove(bookmark) }
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private var searchResults: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索书中文字", text: $query)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .onSubmit { searchFocused = false }
                if !query.isEmpty {
                    Button("清除搜索", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(11)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 11))
            .padding(.horizontal, 18)
            .padding(.bottom, 5)
            .task { searchFocused = true }

            Group {
                if searching {
                    ProgressView("正在搜索…")
                } else if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("全文搜索", systemImage: "magnifyingglass",
                                           description: Text("输入关键字即可查找整本书。"))
                } else if matches.isEmpty {
                    ContentUnavailableView("没有匹配结果", systemImage: "magnifyingglass",
                                           description: Text("试试其他关键字。"))
                } else {
                    List {
                        Section("\(matches.count) 处匹配") {
                            ForEach(matches) { match in
                                row(document.chapter(at: match.id).title, excerpt: match.excerpt, offset: match.id) {
                                    onJump(match.id, match.length)
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func row(_ title: String, excerpt: String? = nil, offset: Int, active: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.subheadline.weight(active ? .semibold : .regular))
                        .foregroundStyle(active ? theme.accent : .primary)
                        .lineLimit(2)
                    if let excerpt {
                        Text(excerpt).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
                Spacer(minLength: 0)
                Text((Double(offset) / Double(max(1, document.length - 1)))
                    .formatted(.percent.precision(.fractionLength(0))))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 31)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func search() async {
        matches = []
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            searching = false
            return
        }
        searching = true
        let term = query
        let document = document
        do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
        let work = Task.detached(priority: .userInitiated) { document.matches(term) }
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled else { return }
        matches = result
        searching = false
    }
}
#endif

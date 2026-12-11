#if os(iOS)
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct MobileBookShelf: View {
    let library: Library

    @State private var selection: Book.ID?
    @State private var bookOpening: MobileBookOpening?
    @State private var columns = NavigationSplitViewVisibility.automatic
    @State private var compactColumn = NavigationSplitViewColumn.sidebar
    @State private var filter = ShelfFilter.all
    @State private var search = ""
    @State private var searching = false
    @State private var importing = false
    @State private var editingCollections = false
    @State private var showingSyncStatus = false
    @State private var checkingSync = false
    @State private var assigningBook: Book?
    @State private var removingBook: Book?
    @State private var titleEdit: BookTitleEdit?
    @State private var readerWarmup = ReaderWarmup()
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var searchFocused: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass

    private let accent = Color(red: 0.25, green: 0.40, blue: 0.33)

    private enum ShelfFilter: Hashable {
        case all, uncategorized, favorites, collection(UUID)
    }

    private var collections: ShelfCollections { library.collections }

    private var filterTitle: String {
        switch filter {
        case .all: "全部图书"
        case .uncategorized: "未分类"
        case .favorites: "收藏"
        case .collection(let id): collections.groups.first { $0.id == id }?.name ?? "全部图书"
        }
    }

    private var visibleBooks: [Book] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let assignments = collections.assignments
        return library.books.filter { book in
            guard term.isEmpty || book.title.localizedStandardContains(term) else { return false }
            switch filter {
            case .all: return true
            case .uncategorized: return assignments[book.id] == nil
            case .favorites: return collections.isFavorite(book.id)
            case .collection(let id): return assignments[book.id] == id
            }
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns, preferredCompactColumn: $compactColumn) {
            shelf
                .navigationTitle("AnyRead")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("搜索书架", systemImage: "magnifyingglass") {
                            searching.toggle()
                            if !searching { search = "" }
                        }
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        syncStatusButton
                        Menu {
                            Button("导入图书", systemImage: "plus") { importing = true }
                            Button("管理分类", systemImage: "folder") { editingCollections = true }
                            if library.canExportToICloudDrive {
                                Button("检查 iCloud Drive", systemImage: "icloud") {
                                    Task { await library.checkICloudDrive() }
                                }
                            }
                        } label: {
                            Label("管理书架", systemImage: "ellipsis")
                        }
                    }
                }
        } detail: {
            if let selection, let book = library.books.first(where: { $0.id == selection }) {
                Group {
                    if book.format == .pdf {
                        PDFReaderView(book: book, library: library, onClose: closeBook)
                    } else if let bookOpening, bookOpening.book.id == book.id {
                        MobileReaderView(book: book, library: library, opening: bookOpening,
                                         readerWarmup: readerWarmup, onClose: closeBook)
                    }
                }
                    .id(book.id)
            } else {
                ContentUnavailableView("请选择一本书", systemImage: "book")
            }
        }
        .tint(accent)
        .fileImporter(isPresented: $importing, allowedContentTypes: BookFormat.importTypes,
                      allowsMultipleSelection: true) { result in
            Task { await importBooks(result) }
        }
        .sheet(isPresented: $editingCollections) { collectionEditor }
        .sheet(item: $assigningBook) { book in assignmentSheet(book) }
        .confirmBookRemoval($removingBook, library: library)
        .onChange(of: Set(library.books.map(\.id))) { _, ids in
            if let selection, !ids.contains(selection) { closeBook() }
        }
        .task(id: selection == nil ? library.books.map(\.id) : []) {
            if selection == nil { await library.loadMissingTextLengths() }
        }
        .task(id: scenePhase == .active && selection == nil && !library.books.isEmpty) {
            if scenePhase == .active, selection == nil, !library.books.isEmpty {
                await Task.yield()
                if !Task.isCancelled { readerWarmup.prepare() }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { readerWarmup.discard() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            readerWarmup.discard()
            library.discardReadingMemoryCache()
        }
        .onChange(of: collections.groups.map(\.id)) { _, ids in
            if case .collection(let id) = filter, !ids.contains(id) { filter = .all }
        }
    }

    private var shelf: some View {
        let books = visibleBooks
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Menu {
                    Picker("显示分类", selection: $filter) {
                        Text("全部图书").tag(ShelfFilter.all)
                        Text("未分类").tag(ShelfFilter.uncategorized)
                        Text("收藏").tag(ShelfFilter.favorites)
                        ForEach(collections.groups) { Text($0.name).tag(ShelfFilter.collection($0.id)) }
                    }
                    Button("管理分类", systemImage: "folder") { editingCollections = true }
                } label: {
                    HStack(spacing: 8) {
                        Text(filterTitle).font(.title2.weight(.semibold)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.primary)
                    .frame(minHeight: 44)
                }
                .accessibilityLabel("书架分类，\(filterTitle)")
                Text("\(books.count) 本").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button("导入", systemImage: "plus") { importing = true }
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 44)
            }
            .padding(.horizontal, 19)
            .padding(.top, 8)

            if searching {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("按书名筛选", text: $search)
                        .focused($searchFocused)
                        .submitLabel(.search)
                        .onSubmit { searchFocused = false }
                    if !search.isEmpty {
                        Button("清除筛选", systemImage: "xmark.circle.fill") { search = "" }
                            .labelStyle(.iconOnly)
                    }
                }
                .padding(10)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
                .padding(.horizontal, 19)
                .padding(.bottom, 6)
                .task { searchFocused = true }
            }

            if let edit = titleEdit {
                InlineBookTitleEditor(edit: edit, library: library) { titleEdit = nil }
                    .id(edit.book.id)
                    .padding(10)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 9))
                    .padding(.horizontal, 19)
                    .padding(.bottom, 6)
            }

            if books.isEmpty {
                emptyShelf.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: grid, spacing: 22) {
                        ForEach(books) { book in tile(book) }
                    }
                    .padding(.horizontal, 19)
                    .padding(.vertical, 14)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .onChange(of: Set(books.map(\.id))) { _, ids in
            if let titleEdit, !ids.contains(titleEdit.book.id) { self.titleEdit = nil }
        }
    }

    private var syncStatusButton: some View {
        Button("同步状态", systemImage: library.hasSync ? "icloud" : "icloud.slash") {
            showingSyncStatus = true
        }
        .accessibilityValue(library.syncStatus)
        .popover(isPresented: $showingSyncStatus, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 10) {
                Text("iCloud 同步").font(.headline)
                Text(library.syncStatus)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if library.hasSync {
                    Button {
                        checkingSync = true
                        Task {
                            await library.syncFromInterface()
                            checkingSync = false
                        }
                    } label: {
                        if checkingSync {
                            ProgressView("正在检查…")
                        } else {
                            Label("检查同步", systemImage: "arrow.clockwise")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(checkingSync)
                }
            }
            .padding(16)
            .frame(maxWidth: 290, alignment: .leading)
            .presentationCompactAdaptation(.popover)
        }
    }

    private var grid: [GridItem] {
        if sizeClass == .regular {
            [GridItem(.adaptive(minimum: 108, maximum: 150), spacing: 18)]
        } else {
            Array(repeating: GridItem(.flexible(minimum: 0), spacing: 13, alignment: .top), count: 3)
        }
    }

    private func tile(_ book: Book) -> some View {
        let availability = library.availability(of: book)
        return Button {
            openBook(book)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                Color.clear
                    .aspectRatio(0.73, contentMode: .fit)
                    .overlay { BookCover(book: book, availability: availability) }
                HStack(spacing: 5) {
                    if let fraction = book.fractionRead {
                        ProgressView(value: fraction)
                            .tint(accent)
                            .layoutPriority(-1)
                            .accessibilityHidden(true)
                        Text(fraction.formatted(.percent.precision(.fractionLength(1))))
                            .monospacedDigit()
                    } else {
                        Text("在读")
                        Spacer(minLength: 0)
                    }
                    BookFormatBadge(format: book.format)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            }
        }
        .buttonStyle(.plain)
        .overlay {
            if titleEdit?.book.id == book.id {
                RoundedRectangle(cornerRadius: 8).strokeBorder(accent, lineWidth: 1.5)
                    .padding(-3)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityLabel(book.title)
        .accessibilityValue("\(book.format.label)，\(availability.title)，\(book.fractionRead?.formatted(.percent.precision(.fractionLength(1))) ?? "在读")")
        .accessibilityAction(named: Text("重命名图书")) { beginRename(book) }
        .contextMenu {
            if library.canExportToICloudDrive {
                Button("导出到 iCloud Drive", systemImage: "icloud.and.arrow.up") {
                    Task { await library.exportToICloudDrive(book) }
                }
            }
            Button("重命名图书", systemImage: "pencil") { beginRename(book) }
            Button("移动到分类", systemImage: "folder") { assigningBook = book }
            let favorite = collections.isFavorite(book.id)
            Button(favorite ? "取消收藏" : "收藏", systemImage: favorite ? "star.slash" : "star") {
                library.updateCollections { $0.toggleFavorite(book.id) }
            }
            Button("删除图书", systemImage: "trash", role: .destructive) { removingBook = book }
        }
    }

    private func beginRename(_ book: Book) {
        searchFocused = false
        titleEdit = BookTitleEdit(book)
    }

    @ViewBuilder
    private var emptyShelf: some View {
        if library.books.isEmpty {
            ContentUnavailableView {
                Label("书架为空", systemImage: "books.vertical")
            } description: {
                Text("添加 TXT、EPUB、PDF、Markdown 或 RTF 文件。")
            } actions: {
                Button("导入图书") { importing = true }.buttonStyle(.borderedProminent)
            }
        } else if !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ContentUnavailableView("没有匹配的书籍", systemImage: "magnifyingglass")
        } else {
            ContentUnavailableView("分类里还没有书", systemImage: "folder",
                                   description: Text("长按书卡，选择「移动到分类」。"))
        }
    }

    @State private var newName = ""
    @State private var editedGroup: ShelfCollection?
    @State private var removingGroup: ShelfCollection?

    private var collectionEditor: some View {
        NavigationStack {
            List {
                Section("新建分类") {
                    HStack {
                        TextField("分类名称", text: $newName)
                        Button("添加") { addCollection() }
                            .disabled(!validName(newName))
                    }
                }
                Section("我的分类") {
                    ForEach(collections.groups) { group in
                        Button(group.name) {
                            newName = group.name
                            editedGroup = group
                        }
                        .swipeActions {
                            Button("移除", role: .destructive) { removingGroup = group }
                        }
                    }
                }
            }
            .navigationTitle("管理分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { newName = ""; editingCollections = false }
                }
            }
            .alert("重命名分类", isPresented: Binding(
                get: { editedGroup != nil },
                set: { if !$0 { editedGroup = nil; newName = "" } }
            ), presenting: editedGroup) { group in
                TextField("分类名称", text: $newName)
                Button("取消", role: .cancel) {}
                Button("保存") { rename(group) }.disabled(!validName(newName, excluding: group.id))
            }
            .confirmationDialog("将书籍移到「未分类」并移除这个分类？", isPresented: Binding(
                get: { removingGroup != nil },
                set: { if !$0 { removingGroup = nil } }
            ), titleVisibility: .visible, presenting: removingGroup) { group in
                Button("移除分类", role: .destructive) { remove(group) }
            }
        }
    }

    private func assignmentSheet(_ book: Book) -> some View {
        NavigationStack {
            List {
                Button("未分类") { assign(book, to: nil) }
                ForEach(collections.groups) { group in
                    Button(group.name) { assign(book, to: group.id) }
                }
                if collections.groups.isEmpty {
                    Text("可在「管理分类」中添加分类。").foregroundStyle(.secondary)
                }
            }
            .navigationTitle("移动到分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { assigningBook = nil }
                }
            }
        }
    }

    private func validName(_ name: String, excluding id: UUID? = nil) -> Bool {
        collections.canUseName(name, excluding: id)
    }

    private func addCollection() {
        library.updateCollections { $0.setName(newName, for: nil) }
        newName = ""
    }

    private func rename(_ group: ShelfCollection) {
        library.updateCollections { $0.setName(newName, for: group.id) }
    }

    private func remove(_ group: ShelfCollection) {
        library.updateCollections { $0.remove(group.id) }
    }

    private func assign(_ book: Book, to id: UUID?) {
        library.updateCollections { $0.assignments[book.id] = id }
        assigningBook = nil
    }

    private func importBooks(_ result: Result<[URL], Error>) async {
        do {
            let urls = try result.get()
            var errors: [String] = []
            for url in urls {
                do { _ = try await library.importFile(url) }
                catch { errors.append("\(url.lastPathComponent) · \(error.localizedDescription)") }
            }
            if !urls.isEmpty {
                filter = .all
                search = ""
                Task { await library.synchronize() }
            }
            if !errors.isEmpty { library.error = errors.joined(separator: "\n") }
        } catch {
            library.error = error.localizedDescription
        }
    }

    private func openBook(_ book: Book) {
        titleEdit = nil
        bookOpening?.cancel()
        if book.format == .pdf {
            bookOpening = nil
        } else {
            let opening = MobileBookOpening(book: book, library: library)
            bookOpening = opening
            opening.start()
        }
        selection = book.id
        compactColumn = .detail
    }

    private func closeBook() {
        bookOpening?.cancel()
        bookOpening = nil
        selection = nil
        compactColumn = .sidebar
    }
}
#endif

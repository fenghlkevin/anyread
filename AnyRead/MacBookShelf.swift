#if os(macOS)
import SwiftUI
import UniformTypeIdentifiers

struct MacBookShelf: View {
    let library: Library

    @AppStorage("MacShelfOrder") private var order = Order.recent
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filter = Filter.all
    @State private var search = ""
    @State private var selectedID: Book.ID?
    @State private var openID: Book.ID?
    @State private var isReading = false
    @State private var showsReaderSurface = false
    @State private var transitionID = UUID()
    @State private var importing = false
    @State private var nameEditor: NameEditor?
    @State private var categoryName = ""
    @State private var removing: ShelfCollection?
    @State private var removingBook: Book?
    @State private var titleEdit: BookTitleEdit?

    private enum Filter: Hashable {
        case all, uncategorized, favorites, reading, unread, collection(UUID)
    }

    private enum Order: String, CaseIterable, Identifiable {
        case recent = "最近阅读"
        case added = "最近导入"
        case title = "书名"
        var id: Self { self }
    }

    private enum NameEditor: Identifiable {
        case new, rename(ShelfCollection)

        var id: String { group?.id.uuidString ?? "new" }
        var group: ShelfCollection? {
            if case .rename(let group) = self { return group }
            return nil
        }
        var title: String { group == nil ? "新建分类" : "重命名分类" }
    }

    private var accent: Color {
        colorScheme == .dark ? Color(red: 0.52, green: 0.76, blue: 0.75) : Color(red: 0.15, green: 0.40, blue: 0.43)
    }

    private var sidebarColor: Color {
        colorScheme == .dark ? Color(red: 0.13, green: 0.18, blue: 0.20) : Color(red: 0.93, green: 0.96, blue: 0.97)
    }

    private var canvasColor: Color {
        colorScheme == .dark ? Color(red: 0.11, green: 0.13, blue: 0.14) : Color(red: 0.995, green: 0.994, blue: 0.986)
    }

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 184), spacing: 25, alignment: .topLeading)]
    private let coverWidth: CGFloat = 124

    var body: some View {
        let books = library.books
        let openBook = books.first { $0.id == openID }
        return ZStack {
            if let openBook {
                Group {
                    if openBook.format == .pdf {
                        if showsReaderSurface {
                            PDFReaderView(book: openBook, library: library, onClose: closeBook)
                        } else {
                            Color(nsColor: .windowBackgroundColor)
                        }
                    } else {
                        MacReaderView(book: openBook, library: library,
                                      showsSurface: showsReaderSurface, onClose: closeBook)
                    }
                }
                .id(openBook.id)
                .transition(.identity)
                .allowsHitTesting(isReading && showsReaderSurface)
                .accessibilityHidden(!isReading || !showsReaderSurface)
            }
            Group {
                if !isReading {
                    shelf(books, collections: library.collections)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: -24)))
                }
            }
            .allowsHitTesting(!isReading)
            .accessibilityHidden(isReading)
            .zIndex(1)
        }
        .frame(minWidth: 690, minHeight: 460)
        .background(canvasColor)
        .clipped()
        .navigationTitle(showsReaderSurface ? openBook?.title ?? "AnyRead" : "AnyRead")
        .toolbar {
            if showsReaderSurface {
                ToolbarItem(placement: .navigation) {
                    Button("返回书架", systemImage: "chevron.left") { closeBook() }
                        .keyboardShortcut("[", modifiers: .command)
                        .help("返回书架 (⌘[)")
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: BookFormat.importTypes,
                      allowsMultipleSelection: true) { result in
            Task { await importBooks(result) }
        }
        .sheet(item: $nameEditor) { editor in editCategory(editor) }
        .confirmBookRemoval($removingBook, library: library)
        .onChange(of: Set(books.map(\.id))) { _, ids in
            if let selectedID, !ids.contains(selectedID) { self.selectedID = nil }
            if let openID, !ids.contains(openID) { closeBook() }
        }
        .onChange(of: library.collections.groups.map(\.id)) { _, ids in
            if case .collection(let id) = filter, !ids.contains(id) { filter = .all }
        }
        .alert("移除分类？", isPresented: Binding(
            get: { removing != nil },
            set: { if !$0 { removing = nil } }
        ), presenting: removing) { group in
            Button("取消", role: .cancel) {}
            Button("移除分类", role: .destructive) {
                library.updateCollections { $0.remove(group.id) }
            }
        } message: { group in
            Text("「\(group.name)」里的书籍会回到未分类。")
        }
    }

    private func shelf(_ books: [Book], collections: ShelfCollections) -> some View {
        let shown = visibleBooks(books, collections: collections)
        return HStack(spacing: 0) {
            sidebar(collections)
            Rectangle().fill(accent.opacity(0.10)).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                header(shown, collections: collections)
                if shown.isEmpty {
                    emptyShelf(total: books.count)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 23) {
                                ForEach(shown) { book in card(book, collections: collections).id(book.id) }
                            }
                            .padding(.horizontal, 34)
                            .padding(.top, 13)
                            .padding(.bottom, 32)
                        }
                        .onAppear {
                            if let selectedID { proxy.scrollTo(selectedID) }
                        }
                        .onChange(of: filter) { _, _ in
                            if let first = shown.first { proxy.scrollTo(first.id, anchor: .top) }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(canvasColor)
            .onChange(of: Set(shown.map(\.id))) { _, ids in
                if let titleEdit, !ids.contains(titleEdit.book.id) { self.titleEdit = nil }
            }
        }
        .tint(accent)
    }

    private func sidebar(_ collections: ShelfCollections) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: "book.closed.fill")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 43, height: 43)
                .background(Color(red: 0.18, green: 0.42, blue: 0.46), in: .rect(cornerRadius: 13))
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)

            Button { importing = true } label: {
                Label("添加图书", systemImage: "plus")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 33)
                    .foregroundStyle(accent)
                    .background(accent.opacity(0.06), in: .rect(cornerRadius: 7))
                    .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(accent.opacity(0.40)) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("o", modifiers: .command)
            .help("导入图书 (⌘O)")
            .padding(.top, 15)
            .padding(.bottom, 24)

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Text("书架")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 9)
                        .padding(.bottom, 4)
                        .accessibilityAddTraits(.isHeader)

                    filterRow("全部图书", symbol: "books.vertical", for: .all)
                    filterRow("未分类", symbol: "tray", for: .uncategorized)
                    filterRow("收藏", symbol: "star", for: .favorites)
                    filterRow("在读", symbol: "book", for: .reading)
                    filterRow("未阅读", symbol: "bookmark", for: .unread)

                    Divider().padding(.vertical, 7)
                    ForEach(collections.groups) { group in
                        filterRow(group.name, symbol: "folder", for: .collection(group.id))
                            .contextMenu {
                                Button("重命名分类") {
                                    categoryName = group.name
                                    nameEditor = .rename(group)
                                }
                                Button("移除分类", role: .destructive) { removing = group }
                            }
                    }
                    Button {
                        categoryName = ""
                        nameEditor = .new
                    } label: {
                        Label("新建分类", systemImage: "plus")
                            .font(.system(size: 13))
                            .foregroundStyle(accent)
                            .frame(maxWidth: .infinity, minHeight: 31, alignment: .leading)
                            .padding(.leading, 9)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider().padding(.bottom, 9)
            Button {
                Task { await library.syncFromInterface() }
            } label: {
                Label(library.syncStatus, systemImage: "icloud")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("检查 iCloud 同步状态")
            .contextMenu {
                if library.canExportToICloudDrive {
                    Button("检查 iCloud Drive", systemImage: "icloud") {
                        Task { await library.checkICloudDrive() }
                    }
                }
            }
        }
        .padding(.horizontal, 17)
        .padding(.top, 19)
        .padding(.bottom, 13)
        .frame(width: 210)
        .background(sidebarColor)
    }

    private func filterRow(_ title: String, symbol: String, for option: Filter) -> some View {
        Button { filter = option } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 15)
                    .foregroundStyle(filter == option ? accent : Color.secondary)
                Text(title).lineLimit(1)
            }
            .font(.system(size: 13, weight: filter == option ? .semibold : .regular))
            .foregroundStyle(filter == option ? accent : Color.primary)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .background(filter == option ? accent.opacity(0.13) : .clear, in: .rect(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(filter == option ? .isSelected : [])
    }

    private func header(_ books: [Book], collections: ShelfCollections) -> some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title(for: filter, collections: collections))
                    .font(.system(size: 28, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("\(books.count) 本")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                if let book = books.first(where: { $0.id == selectedID }) {
                    Button("打开", systemImage: "book") { open(book) }
                        .buttonStyle(.bordered)
                        .keyboardShortcut(.return, modifiers: [])
                        .disabled(titleEdit != nil)
                }
            }
            HStack(spacing: 17) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("按书名筛选", text: $search)
                        .textFieldStyle(.plain)
                        .onSubmit {
                            if let book = books.first(where: { $0.id == selectedID }) ?? (books.count == 1 ? books.first : nil) {
                                open(book)
                            }
                        }
                    if !search.isEmpty {
                        Button("清除筛选", systemImage: "xmark.circle.fill") { search = "" }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 33)
                .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary) }
                Menu {
                    Picker("排序", selection: $order) {
                        ForEach(Order.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Label(order.rawValue, systemImage: "arrow.up.arrow.down")
                        .font(.system(size: 12, weight: .medium))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("排序，\(order.rawValue)")
            }
        }
        .padding(.horizontal, 34)
        .padding(.top, 23)
        .padding(.bottom, 18)
    }

    @ViewBuilder
    private func emptyShelf(total: Int) -> some View {
        Group {
            if total == 0 {
                ContentUnavailableView {
                    Label("书架为空", systemImage: "books.vertical")
                } description: {
                    Text("添加 TXT、EPUB、PDF、Markdown 或 RTF 文件。")
                } actions: {
                    Button("添加图书") { importing = true }.buttonStyle(.borderedProminent)
                }
            } else if !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView("没有匹配的书籍", systemImage: "magnifyingglass",
                                       description: Text("试试其他书名，或切换分类。"))
            } else {
                ContentUnavailableView("这里还没有书", systemImage: "books.vertical")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func card(_ book: Book, collections: ShelfCollections) -> some View {
        if let edit = titleEdit, edit.book.id == book.id {
            cardContents(book, collections: collections) {
                InlineBookTitleEditor(edit: edit, library: library) { titleEdit = nil }
            }
        } else {
            bookCard(book, collections: collections)
        }
    }

    private func cardContents<Caption: View>(_ book: Book, collections: ShelfCollections,
                                             @ViewBuilder caption: () -> Caption) -> some View {
        let selected = book.id == selectedID
        let favorite = collections.isFavorite(book.id)
        let availability = library.availability(of: book)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if book.progress == nil && Calendar.current.isDateInToday(book.addedAt) {
                    Circle().fill(accent).frame(width: 5, height: 5)
                    Text("新添加")
                } else {
                    Text((book.progress?.updatedAt ?? book.addedAt).formatted(
                        .relative(presentation: .numeric).locale(Locale(identifier: "zh-Hans"))
                    ))
                }
                Spacer(minLength: 0)
                if favorite { Image(systemName: "star.fill").foregroundStyle(.orange) }
                BookFormatBadge(format: book.format)
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(width: coverWidth)

            BookCover(book: book, availability: availability, showsTitle: false)
                .frame(width: coverWidth, height: 170)
                .accessibilityHidden(true)

            caption()
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .padding(6)
        .background(selected ? accent.opacity(0.09) : .clear, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? accent.opacity(0.38) : .clear) }
        .contentShape(Rectangle())
    }

    private func bookCard(_ book: Book, collections: ShelfCollections) -> some View {
        let selected = book.id == selectedID
        let favorite = collections.isFavorite(book.id)
        let availability = library.availability(of: book)
        return cardContents(book, collections: collections) {
            Text(book.title)
                .font(.system(size: 14, weight: .medium))
                .lineLimit(2, reservesSpace: true)
        }
        .gesture(TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { action in
            switch action {
            case .first: open(book)
            case .second:
                titleEdit = nil
                selectedID = book.id
            }
        })
        .contextMenu {
            if library.canExportToICloudDrive {
                Button("导出到 iCloud Drive", systemImage: "icloud.and.arrow.up") {
                    Task { await library.exportToICloudDrive(book) }
                }
            }
            Button("打开图书", systemImage: "book") { open(book) }
            Button("重命名图书", systemImage: "pencil") { beginRename(book) }
            Button(favorite ? "取消收藏" : "收藏", systemImage: favorite ? "star.slash" : "star") {
                library.updateCollections { $0.toggleFavorite(book.id) }
            }
            Menu("移动到分类") {
                Button("未分类") { library.updateCollections { $0.assignments[book.id] = nil } }
                ForEach(collections.groups) { group in
                    Button(group.name) { library.updateCollections { $0.assignments[book.id] = group.id } }
                }
            }
            Divider()
            Button("删除图书", systemImage: "trash", role: .destructive) { removingBook = book }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(book.title)
        .accessibilityValue("\(book.format.label)，\(availability.title)，\(book.progress == nil ? "未阅读" : "继续阅读")")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { open(book) }
        .accessibilityAction(named: Text("重命名图书")) { beginRename(book) }
        .help("双击打开 · 右键可重命名、收藏或移动分类")
    }

    private func beginRename(_ book: Book) {
        selectedID = book.id
        titleEdit = BookTitleEdit(book)
    }

    private func editCategory(_ editor: NameEditor) -> some View {
        let valid = library.collections.canUseName(categoryName, excluding: editor.group?.id)
        return VStack(alignment: .leading, spacing: 14) {
            Text(editor.title).font(.headline)
            TextField("分类名称", text: $categoryName)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消", role: .cancel) { nameEditor = nil }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    library.updateCollections { $0.setName(categoryName, for: editor.group?.id) }
                    nameEditor = nil
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!valid)
            }
        }
        .padding(22)
        .frame(width: 330)
        .tint(accent)
    }

    private func title(for filter: Filter, collections: ShelfCollections) -> String {
        switch filter {
        case .all: "全部图书"
        case .uncategorized: "未分类"
        case .favorites: "收藏"
        case .reading: "在读"
        case .unread: "未阅读"
        case .collection(let id): collections.groups.first { $0.id == id }?.name ?? "全部图书"
        }
    }

    private func visibleBooks(_ books: [Book], collections: ShelfCollections) -> [Book] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = books.filter { book in
            guard term.isEmpty || book.title.localizedStandardContains(term) else { return false }
            switch filter {
            case .all: return true
            case .uncategorized: return collections.assignments[book.id] == nil
            case .favorites: return collections.isFavorite(book.id)
            case .reading: return book.progress != nil
            case .unread: return book.progress == nil
            case .collection(let id): return collections.assignments[book.id] == id
            }
        }
        switch order {
        case .recent: return filtered
        case .added: return filtered.sorted { $0.addedAt > $1.addedAt }
        case .title: return filtered.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    private func open(_ book: Book) {
        guard !isReading else { return }
        titleEdit = nil
        let id = UUID()
        transitionID = id
        selectedID = book.id
        showsReaderSurface = false
        openID = book.id
        withAnimation(.easeOut(duration: reduceMotion ? 0.12 : 0.22), completionCriteria: .removed) {
            isReading = true
        } completion: {
            guard transitionID == id else { return }
            showsReaderSurface = true
        }
    }

    private func closeBook() {
        guard isReading else { return }
        let id = UUID()
        transitionID = id
        withAnimation(.easeOut(duration: reduceMotion ? 0.12 : 0.22), completionCriteria: .removed) {
            isReading = false
        } completion: {
            guard transitionID == id else { return }
            showsReaderSurface = false
            openID = nil
        }
    }

    private func importBooks(_ result: Result<[URL], Error>) async {
        do {
            let urls = try result.get()
            var errors: [String] = []
            var firstBook: Book?
            for url in urls {
                do {
                    let book = try await library.importFile(url)
                    if firstBook == nil { firstBook = book }
                } catch {
                    errors.append("\(url.lastPathComponent) · \(error.localizedDescription)")
                }
            }
            if let firstBook {
                filter = .all
                search = ""
                selectedID = firstBook.id
                Task { await library.synchronize() }
            }
            if !errors.isEmpty { library.error = errors.joined(separator: "\n") }
        } catch {
            library.error = error.localizedDescription
        }
    }
}
#endif

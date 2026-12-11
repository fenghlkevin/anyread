import PDFKit
import SwiftUI

struct PDFReaderView: View {
    let book: Book
    let library: Library
    let onClose: () -> Void

    @AppStorage("PDFContinuousScrolling") private var continuous = true
    @State private var document: PDFDocument?
    @State private var downloadProgress: BookDownloadProgress?
    @State private var page = 0
    @State private var sliderPage: Double?
    @State private var jump: PDFJump?
    @State private var interacted = false
    @State private var failure: String?
    @State private var retry = 0
    @State private var unlocked = false
    @State private var password = ""
    @State private var incorrectPassword = false
    @State private var panel: Panel?
    @State private var query = ""
    @State private var results: [SearchResult] = []
    @State private var searching = false
    @State private var showsControls = true

    private enum Panel: String, Identifiable {
        case contents = "目录", bookmarks = "书签", search = "搜索"
        var id: Self { self }
    }

    private struct SearchResult: Identifiable {
        let id = UUID()
        let page: Int
        let selection: PDFSelection
        let excerpt: String
    }

    private struct Chapter: Identifiable {
        let id = UUID()
        let title: String
        let page: Int
        let depth: Int
    }

    private var bookmarks: [Bookmark] { library.bookmarks(for: book.id) }
    private var bookmarkOnPage: Bookmark? { bookmarks.first { $0.offset == page } }
    private var pageCount: Int { document?.pageCount ?? 0 }

    var body: some View {
        Group {
            if let document {
                if document.isLocked && !unlocked {
                    unlockForm(document)
                } else {
                    pages(document)
                }
            } else if let failure {
                ContentUnavailableView {
                    Label("无法打开 PDF", systemImage: "doc")
                } description: {
                    Text(failure)
                } actions: {
                    Button("重试") { retry += 1 }
                }
            } else {
                BookLoadingView(downloading: !library.hasLocalCopy(of: book) && library.hasSync,
                                progress: downloadProgress, onCancel: onClose)
            }
        }
        #if os(iOS)
        .navigationTitle(book.title)
        .toolbar(.hidden, for: .navigationBar)
        .overlay(alignment: .topLeading) {
            if document == nil || (document?.isLocked == true && !unlocked) {
                Button("书架", systemImage: "chevron.left", action: onClose).padding(16)
            }
        }
        .accessibilityAction(.escape, onClose)
        #endif
        .task(id: retry) { await load() }
        .onChange(of: book.progress) { _, progress in
            if !interacted, let offset = progress?.offset, pageCount > 0 {
                go(to: offset, userInitiated: false)
            }
        }
        .sheet(item: $panel, onDismiss: { document?.cancelFindString() }) { panel in
            NavigationStack {
                panelContents(panel)
                    .navigationTitle(panel.rawValue)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { self.panel = nil }
                        }
                    }
            }
            #if os(macOS)
            .frame(width: 460, height: 510)
            #endif
        }
        .task(id: query) { await search() }
        .onReceive(NotificationCenter.default.publisher(for: .PDFDocumentDidFindMatch)) { note in
            guard searching, let document, note.object as? PDFDocument === document,
                  let selection = note.userInfo?[PDFDocumentFoundSelectionKey] as? PDFSelection,
                  let firstPage = selection.pages.first else { return }
            let index = document.index(for: firstPage)
            guard index < document.pageCount else { return }
            let context = selection.copy() as? PDFSelection
            context?.extend(atStart: 25)
            context?.extend(atEnd: 35)
            let excerpt = (context?.string ?? selection.string ?? "").split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            results.append(SearchResult(page: index, selection: selection, excerpt: excerpt))
        }
        .onReceive(NotificationCenter.default.publisher(for: .PDFDocumentDidEndFind)) { note in
            if let document, note.object as? PDFDocument === document { searching = false }
        }
        .onDisappear { document?.cancelFindString() }
    }

    private func pages(_ document: PDFDocument) -> some View {
        PDFSurface(document: document, continuous: continuous, page: page, jump: jump,
                   onPage: { index in
                       guard index != page else { return }
                       page = index
                       interacted = true
                       library.savePosition(index, for: book.id)
                   }, onTap: { showControls(true) })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if showsControls {
                    ZStack {
                        Color.black.opacity(0.10).ignoresSafeArea()
                            .onTapGesture { showControls(false) }
                            .accessibilityHidden(true)
                        VStack(spacing: 0) {
                            toolbar
                            Spacer(minLength: 0)
                            pager
                        }
                    }
                    .transition(.opacity)
                }
            }
            .overlay(alignment: .topTrailing) {
                if !showsControls {
                    icon("ellipsis", "显示阅读菜单") { showControls(true) }
                        .background(.regularMaterial, in: .rect(cornerRadius: 8))
                        .padding(9)
                }
            }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            #if os(iOS)
            icon("chevron.left", "返回书架", action: onClose)
            #endif
            Text(book.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Spacer(minLength: 0)
            Menu {
                Button("目录", systemImage: "list.bullet") { panel = .contents }
                Button("书签", systemImage: "bookmark") { panel = .bookmarks }
                Button("搜索", systemImage: "magnifyingglass") {
                    panel = .search
                    Task { await search() }
                }
                Toggle("连续滚动", isOn: $continuous)
                #if os(macOS)
                Button("切换全屏", systemImage: "arrow.up.left.and.arrow.down.right") {
                    NSApp.keyWindow?.toggleFullScreen(nil)
                }
                #endif
            } label: {
                Label("PDF 工具", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
            }
            .fixedSize()
            icon(bookmarkOnPage == nil ? "bookmark" : "bookmark.fill",
                 bookmarkOnPage == nil ? "标记此页" : "移除此页书签", action: toggleBookmark)
            icon("xmark", "收起阅读菜单") { showControls(false) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.regularMaterial)
    }

    private var pager: some View {
        HStack(spacing: 8) {
            icon("chevron.left", "上一页") { go(to: page - 1) }.disabled(page == 0)
            Slider(value: Binding(get: { sliderPage ?? Double(page) }, set: { sliderPage = $0 }),
                   in: 0...Double(max(1, pageCount - 1)), step: 1) { editing in
                if !editing, let sliderPage {
                    go(to: Int(sliderPage))
                    self.sliderPage = nil
                }
            }
                .disabled(pageCount < 2)
                .accessibilityLabel("阅读页码")
            Text("\(Int(sliderPage ?? Double(page)) + 1) / \(pageCount)")
                .font(.caption.monospacedDigit())
                .fixedSize()
            icon("chevron.right", "下一页") { go(to: page + 1) }.disabled(page + 1 >= pageCount)
            ReadingSyncButton(book: book, library: library)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.regularMaterial)
    }

    private func icon(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 36, height: 35)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        #if os(macOS)
        .help(label)
        #endif
    }

    @ViewBuilder
    private func panelContents(_ panel: Panel) -> some View {
        switch panel {
        case .contents:
            let sections = chapters()
            if sections.isEmpty {
                ContentUnavailableView("此 PDF 未提供目录", systemImage: "list.bullet")
            } else {
                List(sections) { chapter in
                    Button {
                        go(to: chapter.page)
                        self.panel = nil
                    } label: {
                        HStack {
                            Text(chapter.title).padding(.leading, CGFloat(min(5, chapter.depth)) * 12)
                            Spacer()
                            Text("第 \(chapter.page + 1) 页").foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        case .bookmarks:
            if bookmarks.isEmpty {
                ContentUnavailableView("没有书签", systemImage: "bookmark")
            } else {
                List(bookmarks) { bookmark in
                    Button {
                        go(to: bookmark.offset)
                        self.panel = nil
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("第 \(bookmark.offset + 1) 页")
                            Text(bookmark.excerpt).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("移除书签", role: .destructive) {
                            library.setBookmark(for: book.id, offset: bookmark.offset,
                                                excerpt: bookmark.excerpt, isDeleted: true)
                        }
                    }
                }
            }
        case .search:
            VStack(spacing: 6) {
                TextField("搜索 PDF 中的文字", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .padding(14)
                if searching && results.isEmpty {
                    ProgressView("正在搜索…").frame(maxHeight: .infinity)
                } else if results.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "输入关键词" : "未找到匹配文字",
                                           systemImage: "magnifyingglass")
                } else {
                    List(results) { result in
                        Button {
                            go(to: result.page, selection: result.selection)
                            self.panel = nil
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(result.excerpt).lineLimit(2)
                                Text("第 \(result.page + 1) 页").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func chapters() -> [Chapter] {
        guard let document, let root = document.outlineRoot else { return [] }
        var result: [Chapter] = []
        func children(of outline: PDFOutline, depth: Int) {
            for index in 0..<outline.numberOfChildren {
                guard let chapter = outline.child(at: index) else { continue }
                if let page = chapter.destination?.page, let title = chapter.label {
                    let number = document.index(for: page)
                    if number < document.pageCount {
                        result.append(Chapter(title: title, page: number, depth: depth))
                    }
                }
                children(of: chapter, depth: depth + 1)
            }
        }
        children(of: root, depth: 0)
        return result
    }

    private func unlockForm(_ document: PDFDocument) -> some View {
        VStack(spacing: 14) {
            Label("此 PDF 需要密码", systemImage: "lock.doc").font(.headline)
            SecureField("输入密码", text: $password)
                .textFieldStyle(.roundedBorder)
                .onSubmit { unlock(document) }
            if incorrectPassword { Text("密码不正确").font(.caption).foregroundStyle(.red) }
            Button("打开 PDF") { unlock(document) }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: 250)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func unlock(_ document: PDFDocument) {
        incorrectPassword = !document.unlock(withPassword: password)
        if !incorrectPassword {
            password = ""
            unlocked = true
            library.recordTextLength(document.pageCount, for: book.id)
            go(to: book.progress?.offset ?? 0, userInitiated: false)
        }
    }

    private func load() async {
        failure = nil
        downloadProgress = nil
        interacted = false
        do {
            let file = try await library.localFile(for: book, downloadProgress: { downloadProgress = $0 })
            try Task.checkCancellation()
            guard let pdf = PDFDocument(url: file), pdf.isLocked || pdf.pageCount > 0 else { throw ReaderError.invalidPDF }
            document = pdf
            if !pdf.isLocked {
                library.recordTextLength(pdf.pageCount, for: book.id)
                go(to: library.books.first(where: { $0.id == book.id })?.progress?.offset ?? 0, userInitiated: false)
            }
            await library.synchronize()
        } catch is CancellationError {
        } catch {
            failure = error.localizedDescription
        }
    }

    private func go(to index: Int, selection: PDFSelection? = nil, userInitiated: Bool = true) {
        guard pageCount > 0 else { return }
        let index = max(0, min(index, pageCount - 1))
        page = index
        jump = PDFJump(page: index, selection: selection)
        if userInitiated {
            interacted = true
            library.savePosition(index, for: book.id)
        }
    }

    private func toggleBookmark() {
        let source = document?.page(at: page)?.string?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let description = source.flatMap { $0.isEmpty ? nil : String($0.prefix(86)) } ?? "第 \(page + 1) 页"
        library.setBookmark(for: book.id, offset: page, excerpt: description, isDeleted: bookmarkOnPage != nil)
    }

    private func search() async {
        document?.cancelFindString()
        results = []
        searching = false
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard panel == .search, let document, !term.isEmpty else { return }
        do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
        searching = true
        document.beginFindString(term, withOptions: .caseInsensitive)
    }

    private func showControls(_ visible: Bool) {
        withAnimation(.easeInOut(duration: 0.16)) { showsControls = visible }
    }
}

private struct PDFJump {
    let id = UUID()
    let page: Int
    var selection: PDFSelection?
}

private struct PDFSurface: ReaderRepresentable {
    let document: PDFDocument
    let continuous: Bool
    let page: Int
    let jump: PDFJump?
    let onPage: (Int) -> Void
    let onTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    #if os(macOS)
    func makeNSView(context: Context) -> PDFView { makeView(context.coordinator) }
    func updateNSView(_ view: PDFView, context: Context) { context.coordinator.update(self, view: view) }
    #else
    func makeUIView(context: Context) -> PDFView { makeView(context.coordinator) }
    func updateUIView(_ view: PDFView, context: Context) { context.coordinator.update(self, view: view) }
    #endif

    private func makeView(_ coordinator: Coordinator) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displaysPageBreaks = true
        NotificationCenter.default.addObserver(coordinator, selector: #selector(Coordinator.pageChanged(_:)),
                                               name: .PDFViewPageChanged, object: view)
        #if os(macOS)
        let tap = NSClickGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped))
        #else
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped))
        tap.cancelsTouchesInView = false
        #endif
        tap.delegate = coordinator
        view.addGestureRecognizer(tap)
        return view
    }

    @MainActor
    final class Coordinator: NSObject {
        private var parent: PDFSurface
        private var isUpdating = false
        private var lastJump: UUID?
        private var continuous: Bool?

        init(_ parent: PDFSurface) { self.parent = parent }

        func update(_ latest: PDFSurface, view: PDFView) {
            parent = latest
            isUpdating = true
            defer { isUpdating = false }
            let changedDocument = view.document !== latest.document
            if changedDocument { view.document = latest.document }
            let changedDisplay = continuous != latest.continuous
            if changedDisplay {
                continuous = latest.continuous
                view.displayMode = latest.continuous ? .singlePageContinuous : .singlePage
                view.displayDirection = latest.continuous ? .vertical : .horizontal
                view.autoScales = true
            }
            let newJump = latest.jump?.id != lastJump
            guard changedDocument || changedDisplay || newJump,
                  let target = latest.document.page(at: latest.page) else { return }
            lastJump = latest.jump?.id
            view.go(to: target)
            if newJump, let found = latest.jump?.selection {
                view.setCurrentSelection(found, animate: false)
                view.scrollSelectionToVisible(nil)
            } else {
                view.clearSelection()
            }
        }

        @objc func pageChanged(_ note: Notification) {
            guard !isUpdating, let view = note.object as? PDFView, let current = view.currentPage else { return }
            let index = parent.document.index(for: current)
            guard index < parent.document.pageCount else { return }
            parent.onPage(index)
        }

        @objc func tapped() { parent.onTap() }
    }
}

#if os(macOS)
extension PDFSurface.Coordinator: NSGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: NSGestureRecognizer) -> Bool { true }
}
#else
extension PDFSurface.Coordinator: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
}
#endif

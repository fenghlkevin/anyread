#if os(macOS)
import AppKit
import SwiftUI

struct MacReaderView: View {
    let book: Book
    let library: Library
    let readerWarmup: ReaderWarmup
    let showsSurface: Bool
    let onClose: () -> Void

    @AppStorage("MacReaderTheme") private var theme = ReaderTheme.sand
    @AppStorage("ReaderFontSize") private var fontSize = 21.0
    @AppStorage("MacReaderMode") private var mode = ReaderMode.scroll
    @AppStorage("MacReaderFont") private var font = ReaderFont.standard
    @AppStorage("MacReaderLocalFont") private var localFont = ""
    @AppStorage("MacReaderBold") private var bold = false
    @AppStorage("MacReaderLeading") private var leading = 1.75
    @AppStorage("MacReaderWidth") private var width = 1000
    @AppStorage("MacReaderSpread") private var spread = ReaderSpread.auto
    @AppStorage("MacReaderSelectionMenu") private var selectionMenu = ReaderSelectionMenu.secondaryClick
    @AppStorage("MacReaderDirectory") private var directoryVisible = true

    @State private var document: TextDocument?
    @State private var readerReady = false
    @State private var downloadProgress: BookDownloadProgress?
    @State private var position = ReaderPosition(offset: 0, page: 1, pages: 1, userInitiated: false)
    @State private var jump = ReaderJump(offset: 0)
    @State private var turn: ReaderTurn?
    @State private var interaction = false
    @State private var failure: String?
    @State private var retry = 0
    @State private var settingsVisible = false
    @State private var appearanceVisible = false
    @State private var fullScreen = false
    @State private var showsControls = false
    @State private var panel = Panel.chapters
    @State private var query = ""
    @State private var results: [TextMatch] = []
    @State private var searching = false
    @State private var selectedMatch: Int?
    @State private var sliderValue: Double?
    @FocusState private var searchFocused: Bool

    private enum Panel {
        case chapters, bookmarks, search
    }

    private var layout: ReaderLayout {
        ReaderLayout(colors: theme.webColors, paged: mode == .paged, spread: spread.rawValue,
                     selection: selectionMenu.rawValue, width: width, family: font.css(localName: localFont),
                     size: fontSize, bold: bold, leading: leading)
    }

    private var bookmarks: [Bookmark] { library.bookmarks(for: book.id) }
    private var currentBookmark: Bookmark? { bookmarks.first { $0.offset == position.offset } }

    var body: some View {
        Group {
            if !showsSurface {
                theme.paper
            } else if let failure {
                ContentUnavailableView {
                    Label("无法打开书籍", systemImage: "book.closed")
                } description: {
                    Text(failure)
                } actions: {
                    Button("重试") {
                        document = nil
                        readerReady = false
                        retry += 1
                    }
                }
            } else if let document {
                reader(document)
                    .overlay {
                        if !readerReady { loadingView }
                    }
            } else {
                loadingView
            }
        }
        .background(theme.paper)
        .task(id: retry) { await load() }
        .onChange(of: book.progress) { _, progress in
            if document != nil, !interaction, let offset = progress?.offset, offset != position.offset {
                jump = ReaderJump(offset: offset)
            }
        }
        .task(id: query) { await search() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            if note.object as? NSWindow == NSApp.keyWindow { fullScreen = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            if note.object as? NSWindow == NSApp.keyWindow { fullScreen = false }
        }
        .onAppear { fullScreen = NSApp.keyWindow?.styleMask.contains(.fullScreen) ?? false }
    }

    private var loadingView: some View {
        BookLoadingView(downloading: document == nil && !library.hasLocalCopy(of: book) && library.hasSync,
                        progress: downloadProgress, onCancel: onClose)
            .background(theme.paper)
    }

    private func reader(_ document: TextDocument) -> some View {
        ReaderWebView(
            document: document, layout: layout, jump: jump, turn: turn, currentOffset: position.offset,
            onPosition: updatePosition,
            onSearch: { text in showSearch(text) },
            onError: { failure = $0 },
            onTap: { setControlsVisible(true) },
            onReady: {
                readerReady = true
                Task { await library.synchronize() }
            },
            warmup: readerWarmup
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            ZStack {
                if showsControls {
                    Color.black.opacity(theme == .night ? 0.27 : 0.12)
                        .onTapGesture { setControlsVisible(false) }
                        .accessibilityHidden(true)
                }
                VStack(spacing: 0) {
                    controls(document)
                    Divider().overlay(theme.ink.opacity(0.10))
                    HStack(spacing: 0) {
                        if directoryVisible && showsControls {
                            sidePanel(document)
                                .frame(width: 216)
                                .background(theme.paper)
                            Rectangle().fill(theme.ink.opacity(0.12)).frame(width: 1)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxHeight: .infinity)
                    Divider().overlay(theme.ink.opacity(0.10))
                    statusBar(document).background(theme.paper)
                }
                .opacity(showsControls ? 1 : 0)
                .allowsHitTesting(showsControls)
                .accessibilityHidden(!showsControls)
            }
        }
        .overlay(alignment: .topTrailing) {
            if !showsControls {
                icon("ellipsis", "显示阅读菜单") { setControlsVisible(true) }
                    .background(theme.panel, in: .rect(cornerRadius: 7))
                    .padding(10)
            }
        }
        .foregroundStyle(theme.ink)
        .background(theme.paper)
        .tint(theme.accent)
    }

    private func controls(_ document: TextDocument) -> some View {
        HStack(spacing: 10) {
            icon(directoryVisible ? "sidebar.left" : "sidebar.leading",
                 directoryVisible ? "隐藏目录" : "显示目录", active: directoryVisible) {
                if panel != .chapters { panel = .chapters; directoryVisible = true }
                else { directoryVisible.toggle() }
            }
            Picker("阅读模式", selection: $mode) {
                ForEach(ReaderMode.allCases) { choice in Text(choice.name).tag(choice) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()

            Spacer(minLength: 2)

            icon("textformat.size", "配色与字号", active: appearanceVisible) { appearanceVisible.toggle() }
                .popover(isPresented: $appearanceVisible, arrowEdge: .bottom) { appearance }
            icon("slider.horizontal.3", "更多阅读设置", active: settingsVisible) { settingsVisible.toggle() }
                .popover(isPresented: $settingsVisible, arrowEdge: .bottom) { settings }

            separator

            icon(currentBookmark == nil ? "bookmark" : "bookmark.fill",
                 currentBookmark == nil ? "添加书签" : "移除当前位置书签",
                 active: currentBookmark != nil) {
                toggleBookmark(document)
            }
            .keyboardShortcut("d", modifiers: .command)
            icon("text.book.closed", "书签列表", active: directoryVisible && panel == .bookmarks) {
                togglePanel(.bookmarks)
            }
            icon("magnifyingglass", "全文搜索", active: directoryVisible && panel == .search) {
                if directoryVisible && panel == .search { directoryVisible = false }
                else { showSearch() }
            }
            .keyboardShortcut("f", modifiers: .command)
            icon(fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                 fullScreen ? "退出全屏" : "进入全屏") {
                NSApp.keyWindow?.toggleFullScreen(nil)
            }
            icon("xmark", "收起阅读菜单") { setControlsVisible(false) }
                .keyboardShortcut(.escape, modifiers: [])
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
        .background(theme.panel)
    }

    private var separator: some View {
        Rectangle().fill(theme.ink.opacity(0.15)).frame(width: 1, height: 19)
    }

    private func icon(_ symbol: String, _ label: String, active: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? theme.accent : theme.ink)
                .frame(width: 31, height: 30)
                .background(active ? theme.accent.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(label)
    }

    private func sidePanel(_ document: TextDocument) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                panelTab("章节", .chapters)
                panelTab("书签", .bookmarks)
                panelTab("搜索", .search)
            }
            .padding(12)
            Divider().overlay(theme.ink.opacity(0.08))
            switch panel {
            case .chapters:
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(document.chapters) { chapter in
                                panelRow(chapter.title, detail: percentage(chapter.id, in: document),
                                         active: document.chapter(at: position.offset).id == chapter.id) {
                                    go(to: chapter.id)
                                }
                                .id(chapter.id)
                            }
                        }
                        .padding(9)
                    }
                    .onAppear { proxy.scrollTo(document.chapter(at: position.offset).id, anchor: .center) }
                    .onChange(of: document.chapter(at: position.offset).id) { _, id in
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            case .bookmarks:
                if bookmarks.isEmpty {
                    panelMessage("没有书签", detail: "用工具栏的书签按钮标记当前位置。", symbol: "bookmark")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(bookmarks) { bookmark in
                                panelRow(document.chapter(at: bookmark.offset).title,
                                         detail: percentage(bookmark.offset, in: document),
                                         subtitle: bookmark.excerpt, active: currentBookmark?.id == bookmark.id) {
                                    go(to: bookmark.offset)
                                }
                                .contextMenu {
                                    Button("移除书签", role: .destructive) {
                                        library.setBookmark(for: book.id, offset: bookmark.offset,
                                                            excerpt: bookmark.excerpt, isDeleted: true)
                                    }
                                }
                            }
                        }
                        .padding(9)
                    }
                }
            case .search:
                searchPanel(document)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.panel)
    }

    private func panelTab(_ title: String, _ tab: Panel) -> some View {
        Button {
            if tab == .search { showSearch() }
            else { panel = tab }
        } label: {
            Text(title)
                .font(.system(size: 12, weight: panel == tab ? .semibold : .regular))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(panel == tab ? theme.paper : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(panel == tab ? .isSelected : [])
    }

    private func panelRow(_ title: String, detail: String, subtitle: String? = nil,
                          active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title)
                        .font(.system(size: 13, weight: active ? .semibold : .regular))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(detail)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(theme.ink.opacity(0.68))
                }
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.ink.opacity(0.78))
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .background(active ? theme.accent.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func panelMessage(_ title: String, detail: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: symbol).font(.system(size: 18))
            Text(title).font(.callout.weight(.semibold))
            Text(detail).font(.caption).foregroundStyle(theme.ink.opacity(0.76))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(17)
    }

    private func searchPanel(_ document: TextDocument) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("搜索书中文字", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .onSubmit {
                    if let next = results.first(where: { $0.id > (selectedMatch ?? -1) }) ?? results.first {
                        select(next)
                    }
                }
                .padding(12)
            if searching {
                ProgressView().controlSize(.small).padding(.horizontal, 14)
            } else if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                panelMessage("全文搜索", detail: "输入关键字，选择结果跳到正文。", symbol: "magnifyingglass")
            } else if results.isEmpty {
                panelMessage("没有匹配结果", detail: "试试其他关键字。", symbol: "magnifyingglass")
            } else {
                Text("\(results.count) 处匹配")
                    .font(.caption)
                    .foregroundStyle(theme.ink.opacity(0.72))
                    .padding(.horizontal, 14)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(results) { match in
                                panelRow(document.chapter(at: match.id).title,
                                         detail: percentage(match.id, in: document),
                                         subtitle: match.excerpt, active: selectedMatch == match.id) {
                                    select(match)
                                }
                                .id(match.id)
                            }
                        }
                        .padding(9)
                    }
                    .onChange(of: selectedMatch) { _, id in
                        if let id { proxy.scrollTo(id, anchor: .center) }
                    }
                }
            }
        }
    }

    private var appearance: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("阅读外观").font(.headline)
            HStack(spacing: 10) {
                ForEach(ReaderTheme.allCases) { choice in
                    Button { theme = choice } label: {
                        VStack(spacing: 5) {
                            Circle().fill(choice.paper)
                                .overlay { Circle().strokeBorder(choice.accent, lineWidth: theme == choice ? 2 : 1) }
                                .overlay {
                                    if theme == choice {
                                        Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(choice.accent)
                                    }
                                }
                                .frame(width: 29, height: 29)
                            Text(choice.name).font(.caption2)
                        }
                        .frame(width: 46)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(theme == choice ? .isSelected : [])
                }
            }
            Divider()
            Stepper(value: $fontSize, in: 14...42, step: 1) {
                Text("字号  \(Int(fontSize))").monospacedDigit()
            }
        }
        .padding(17)
        .frame(width: 300)
        .foregroundStyle(Color.primary)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("排版与操作").font(.headline)
            Divider()
            Picker("字体", selection: $font) {
                ForEach(ReaderFont.allCases) { choice in Text(choice.name).tag(choice) }
            }
            if font == .local {
                Picker("本机字体", selection: $localFont) {
                    Text("系统默认").tag("")
                    ForEach(NSFontManager.shared.availableFontFamilies.sorted(), id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
            }
            Toggle("文字加粗", isOn: $bold)
            Picker("行间距", selection: $leading) {
                ForEach([1.0, 1.2, 1.5, 1.75, 2.0], id: \.self) { value in
                    Text(value.formatted()).tag(value)
                }
            }
            Divider()
            Picker("滚动阅读最大宽度", selection: $width) {
                ForEach([800, 1000, 1200, 1400], id: \.self) { value in Text(String(value)).tag(value) }
            }
            Picker("翻页版式", selection: $spread) {
                ForEach(ReaderSpread.allCases) { choice in Text(choice.name).tag(choice) }
            }
            Picker("文字划选菜单", selection: $selectionMenu) {
                ForEach(ReaderSelectionMenu.allCases) { choice in Text(choice.name).tag(choice) }
            }
        }
        .padding(17)
        .frame(width: 330)
        .foregroundStyle(Color.primary)
    }

    private func statusBar(_ document: TextDocument) -> some View {
        HStack(spacing: 10) {
            if mode == .paged {
                icon("chevron.left", "上一页") { turn = ReaderTurn(direction: -1) }
                    .disabled(position.page <= 1)
                Text("\(position.page) / \(position.pages)")
                    .monospacedDigit()
                    .fixedSize()
                    .accessibilityLabel("第 \(position.page) 页，共 \(position.pages) 页")
                icon("chevron.right", "下一页") { turn = ReaderTurn(direction: 1) }
                    .disabled(position.page >= position.pages)
            } else {
                Text(document.chapter(at: position.offset).title)
                    .lineLimit(1)
                    .frame(maxWidth: 164, alignment: .leading)
            }
            Slider(value: Binding(
                get: { sliderValue ?? Double(position.offset) },
                set: { sliderValue = $0 }
            ), in: 0...Double(max(1, document.length - 1))) { editing in
                if !editing, let value = sliderValue {
                    go(to: Int(value.rounded()))
                    sliderValue = nil
                }
            }
            .controlSize(.small)
            .accessibilityLabel("阅读进度")
            Text(percentage(sliderValue.map { Int($0) } ?? position.offset, in: document))
                .monospacedDigit()
                .frame(minWidth: 34, alignment: .trailing)
            Divider().frame(height: 16)
            ReadingSyncButton(book: book, library: library)
                .foregroundStyle(theme.ink.opacity(0.8))
        }
        .font(.caption)
        .padding(.horizontal, 13)
        .frame(height: 41)
        .background(theme.panel.opacity(0.56))
    }

    private func percentage(_ offset: Int, in document: TextDocument) -> String {
        let fraction = Double(offset) / Double(max(1, document.length - 1))
        return min(1, max(0, fraction)).formatted(.percent.precision(.fractionLength(0)))
    }

    private func load() async {
        failure = nil
        downloadProgress = nil
        interaction = false
        do {
            let (current, parsed) = try await library.openDocument(book, downloadProgress: { downloadProgress = $0 })
            try Task.checkCancellation()
            let initial = current.progress?.offset ?? 0
            jump = ReaderJump(offset: initial)
            document = parsed
        } catch is CancellationError {
        } catch {
            failure = error.localizedDescription
        }
    }

    private func updatePosition(_ update: ReaderPosition) {
        position = update
        if update.userInitiated {
            interaction = true
            selectedMatch = nil
            library.savePosition(update.offset, for: book.id)
        }
    }

    private func go(to offset: Int, matchLength: Int = 0) {
        interaction = true
        jump = ReaderJump(offset: offset, matchLength: matchLength)
        library.savePosition(offset, for: book.id)
    }

    private func toggleBookmark(_ document: TextDocument) {
        let offset = position.offset
        library.setBookmark(for: book.id, offset: offset, excerpt: document.excerpt(at: offset),
                            isDeleted: currentBookmark != nil)
    }

    private func togglePanel(_ target: Panel) {
        if directoryVisible && panel == target { directoryVisible = false }
        else { panel = target; directoryVisible = true }
    }

    private func showSearch(_ text: String? = nil) {
        setControlsVisible(true)
        panel = .search
        directoryVisible = true
        if let text { query = text }
        Task { @MainActor in
            await Task.yield()
            searchFocused = true
        }
    }

    private func setControlsVisible(_ visible: Bool) {
        if !visible {
            appearanceVisible = false
            settingsVisible = false
            searchFocused = false
        }
        withAnimation(.easeInOut(duration: 0.16)) { showsControls = visible }
    }

    private func search() async {
        results = []
        selectedMatch = nil
        guard let document, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            searching = false
            return
        }
        searching = true
        let term = query
        do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
        let work = Task.detached(priority: .userInitiated) { document.matches(term) }
        let matches = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled else { return }
        results = matches
        searching = false
    }

    private func select(_ match: TextMatch) {
        selectedMatch = match.id
        go(to: match.id, matchLength: match.length)
    }
}
#endif

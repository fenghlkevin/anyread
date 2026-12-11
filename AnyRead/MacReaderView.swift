#if os(macOS)
import AppKit
import SwiftUI

struct MacReaderView: View {
    let book: Book
    let library: Library
    let showsSurface: Bool
    let onClose: () -> Void

    @AppStorage("MacReaderTopBar") private var topBarVisible = true
    @AppStorage("MacReaderBottomBar") private var bottomBarVisible = true
    @AppStorage("MacReaderDirectory") private var directoryVisible = true
    @AppStorage("MacReaderTheme") private var theme = ReaderTheme.sand
    @AppStorage("ReaderFontSize") private var fontSize = 21.0
    @AppStorage("MacReaderMode") private var mode = ReaderMode.scroll
    @AppStorage("MacReaderFont") private var font = ReaderFont.standard
    @AppStorage("MacReaderLocalFont") private var localFont = ""
    @AppStorage("MacReaderBold") private var bold = false
    @AppStorage("MacReaderLeading") private var leading = 1.75
    @AppStorage("MacReaderWidth") private var width = 1000
    @AppStorage("MacReaderSpread") private var spread = ReaderSpread.auto
    @AppStorage("MacReaderSelectionMenu") private var selectionMenu = ReaderSelectionMenu.automatic
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
    @State private var fullScreen = false
    @State private var panel = Panel.chapters
    @State private var query = ""
    @State private var results: [TextMatch] = []
    @State private var searching = false
    @State private var selectedMatch: Int?
    @State private var sliderValue: Double?
    @State private var locationDraft = ""
    @State private var editingMark: ReaderMark?
    @FocusState private var locationFocused: Bool
    @FocusState private var searchFocused: Bool

    private enum Panel {
        case chapters, bookmarks, notes, search
    }

    private let toolbarHeight: CGFloat = 50
    private let statusBarHeight: CGFloat = 41
    private let dividerHeight: CGFloat = 1
    private let sidebarWidth: CGFloat = 216

    private var topInset: CGFloat { toolbarHeight + dividerHeight }
    private var bottomInset: CGFloat { statusBarHeight + dividerHeight }
    private var readingColumnInset: CGFloat { (sidebarWidth + dividerHeight) / 2 }
    private var readingColumnOffset: CGFloat { directoryVisible ? readingColumnInset : 0 }
    private var readingColumnAnimation: Animation? { reduceMotion ? nil : chromeAnimation }
    private var compactProgressVisible: Bool { !topBarVisible && !bottomBarVisible }
    private var chromeAnimation: Animation { .easeInOut(duration: reduceMotion ? 0.12 : 0.24) }

    private func chromeTransition(from edge: Edge) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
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
                        if !readerReady {
                            loadingView
                                .task {
                                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                                    guard !Task.isCancelled, !readerReady, failure == nil else { return }
                                    failure = "显示正文超时，请重试。"
                                }
                        }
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
        .sheet(item: $editingMark) { mark in
            if let document {
                markEditor(mark, in: document)
            }
        }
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
                        progress: downloadProgress, onCancel: onClose,
                        localMessage: document == nil ? "正在读取文件…" : "正在显示正文…")
            .background(theme.paper)
    }

    private func reader(_ document: TextDocument) -> some View {
        ReaderWebView(
            document: document, layout: layout, jump: jump, turn: turn, currentOffset: position.offset,
            onPosition: updatePosition,
            onSearch: { text in showSearch(text) },
            onError: { failure = $0 },
            onTap: toggleBars,
            onReady: {
                readerReady = true
                Task { await library.synchronize() }
            },
            marks: library.readerMarks(for: book.id),
            onMark: { range, color in addMark(range, color: color) }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if mode == .scroll {
                LinearGradient(colors: [theme.paper.opacity(0), theme.paper],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 14)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        // Move the reading column without changing WebKit's viewport size.
        .padding(.horizontal, readingColumnInset)
        .offset(x: readingColumnOffset)
        .animation(readingColumnAnimation, value: directoryVisible)
        .padding(.top, topInset)
        .padding(.bottom, bottomInset)
        .overlay(alignment: .leading) {
            ZStack(alignment: .leading) {
                if directoryVisible {
                    HStack(spacing: 0) {
                        sidePanel(document)
                            .frame(width: sidebarWidth)
                            .background(theme.panel)
                        Divider().frame(width: dividerHeight)
                    }
                    .transition(chromeTransition(from: .leading))
                }
            }
            .frame(width: sidebarWidth + dividerHeight, alignment: .leading)
            .frame(maxHeight: .infinity)
            .clipped()
            .animation(chromeAnimation, value: directoryVisible)
            .allowsHitTesting(directoryVisible)
        }
        // These overlays cover the sidebar at the edges without resizing its scroll view.
        .overlay(alignment: .top) {
            ZStack(alignment: .top) {
                if topBarVisible {
                    VStack(spacing: 0) {
                        controls(document)
                        Divider().frame(height: dividerHeight)
                    }
                    .transition(chromeTransition(from: .top))
                    .zIndex(1)
                } else if readerReady {
                    compactChapter(document)
                        .allowsHitTesting(false)
                        .overlay(alignment: .trailing) {
                            icon("chevron.down", "展开上下栏", action: toggleBars)
                                .padding(.trailing, 14)
                        }
                        .transition(.opacity)
                }
            }
            .frame(height: topInset, alignment: .top)
            .clipped()
            .animation(chromeAnimation, value: topBarVisible)
        }
        .overlay(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                if bottomBarVisible {
                    VStack(spacing: 0) {
                        Divider().frame(height: dividerHeight)
                        statusBar(document)
                    }
                    .transition(chromeTransition(from: .bottom))
                    .zIndex(1)
                } else if compactProgressVisible {
                    compactProgress(document)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .frame(height: bottomInset, alignment: .bottom)
            .clipped()
            .animation(chromeAnimation, value: bottomBarVisible)
            .animation(chromeAnimation, value: compactProgressVisible)
            .allowsHitTesting(bottomBarVisible)
        }
        .clipped()
        .foregroundStyle(theme.ink)
        .background(theme.paper)
        .tint(theme.accent)
    }

    private func controls(_ document: TextDocument) -> some View {
        GeometryReader { geometry in
            let showLabels = geometry.size.width >= 900
            HStack(spacing: showLabels ? 13 : 7) {
                HStack(spacing: 4) {
                    let chaptersVisible = directoryVisible && panel == .chapters
                    icon("sidebar.left", chaptersVisible ? "隐藏左侧目录" : "显示左侧目录",
                         active: chaptersVisible) { togglePanel(.chapters) }
                    icon("note.text", "笔记", active: directoryVisible && panel == .notes) {
                        togglePanel(.notes)
                    }
                }

                separator
                readingModeMenu
                separator

                HStack(spacing: 7) {
                    if showLabels { toolbarLabel("配色") }
                    themeControls
                        .padding(.horizontal, 4)
                        .frame(height: 30)
                        .background(controlGroupBackground, in: RoundedRectangle(cornerRadius: 7))
                }
                HStack(spacing: 7) {
                    if showLabels { toolbarLabel("字号") }
                    fontSizeControls
                }

                separator
                icon("slider.horizontal.3", "更多阅读设置", active: settingsVisible,
                     showsLabel: showLabels) { settingsVisible.toggle() }
                    .popover(isPresented: $settingsVisible, arrowEdge: .bottom) { settings }

                Spacer(minLength: 6)
                HStack(spacing: 5) {
                    HStack(spacing: 0) {
                        icon(currentBookmark == nil ? "bookmark" : "bookmark.fill",
                             currentBookmark == nil ? "添加书签" : "移除当前位置书签",
                             active: currentBookmark != nil) {
                            toggleBookmark(document)
                        }
                        .keyboardShortcut("d", modifiers: .command)
                        Rectangle().fill(theme.ink.opacity(0.16)).frame(width: 1, height: 14)
                        icon("chevron.down", "书签列表", active: directoryVisible && panel == .bookmarks) {
                            togglePanel(.bookmarks)
                        }
                    }
                    .background(controlGroupBackground, in: RoundedRectangle(cornerRadius: 7))
                    icon("magnifyingglass", "全文搜索", active: directoryVisible && panel == .search) {
                        if directoryVisible && panel == .search { directoryVisible = false }
                        else { showSearch() }
                    }
                    .keyboardShortcut("f", modifiers: .command)
                }

                separator
                HStack(spacing: 4) {
                    icon(fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                         fullScreen ? "退出全屏" : "进入全屏") {
                        NSApp.keyWindow?.toggleFullScreen(nil)
                    }
                    icon("chevron.up", "收起上下栏", action: toggleBars)
                }
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: toolbarHeight)
        .background(theme.panel)
    }

    private func toolbarLabel(_ label: String) -> some View {
        Text(label)
            .font(.caption)
            .foregroundStyle(theme.ink.opacity(0.72))
            .fixedSize()
    }

    private var controlGroupBackground: Color { theme.ink.opacity(0.065) }

    private var fontSizeControls: some View {
        HStack(spacing: 0) {
            icon("textformat.size.smaller", "减小字号") { fontSize = max(14, fontSize - 1) }
                .disabled(fontSize <= 14)
            Text(fontSize, format: .number.precision(.fractionLength(0)))
                .font(.caption.monospacedDigit())
                .frame(minWidth: 24)
                .accessibilityLabel("当前字号")
            icon("textformat.size.larger", "增大字号") { fontSize = min(42, fontSize + 1) }
                .disabled(fontSize >= 42)
        }
        .background(controlGroupBackground, in: RoundedRectangle(cornerRadius: 7))
    }

    private var readingModeMenu: some View {
        Menu {
            Picker("阅读模式", selection: $mode) {
                Text("滚动模式").tag(ReaderMode.scroll)
                Text("翻页模式").tag(ReaderMode.paged)
            }
            .pickerStyle(.inline)

            if mode == .paged {
                Divider()
                Picker("翻页版式", selection: $spread) {
                    ForEach(ReaderSpread.allCases) { choice in Text(choice.name).tag(choice) }
                }
                .pickerStyle(.inline)
            }
        } label: {
            Label("阅读模式", systemImage: "rectangle.split.2x1")
                .font(.caption.weight(.medium))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("阅读模式")
        .accessibilityLabel("阅读模式")
    }

    private var themeControls: some View {
        HStack(spacing: 4) {
            ForEach(ReaderTheme.allCases) { choice in
                Button { theme = choice } label: {
                    Circle()
                        .fill(choice.paper)
                        .overlay { Circle().strokeBorder(theme.ink, lineWidth: theme == choice ? 2 : 0.5) }
                        .frame(width: 15, height: 15)
                        .frame(width: 21, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(choice.name)
                .accessibilityLabel(choice.name)
                .accessibilityAddTraits(theme == choice ? .isSelected : [])
            }
        }
    }

    private func toggleBars() {
        let show = !topBarVisible
        topBarVisible = show
        bottomBarVisible = show
    }

    private var separator: some View {
        Rectangle().fill(theme.ink.opacity(0.20)).frame(width: 1, height: 18)
    }

    private func icon(_ symbol: String, _ label: String, active: Bool = false,
                      showsLabel: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                if showsLabel { Text(label).font(.caption) }
            }
            .foregroundStyle(active ? theme.accent : theme.ink)
            .padding(.horizontal, showsLabel ? 7 : 0)
            .frame(minWidth: 31, minHeight: 30)
            .background(active ? theme.accent.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(label)
    }

    private func sidePanel(_ document: TextDocument) -> some View {
        let chapterID = document.chapter(at: position.offset).id
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                panelTab("章节", .chapters)
                panelTab("书签", .bookmarks)
                panelTab("笔记", .notes)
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
                                         active: chapterID == chapter.id) {
                                    go(to: chapter.id)
                                }
                                .id(chapter.id)
                            }
                        }
                        .padding(9)
                    }
                    .task(id: readerReady ? chapterID : nil) {
                        guard readerReady else { return }
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        proxy.scrollTo(chapterID, anchor: .center)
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
            case .notes:
                notesPanel(document)
            case .search:
                searchPanel(document)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.panel)
    }

    private func notesPanel(_ document: TextDocument) -> some View {
        let marks = library.readerMarks(for: book.id)
        return Group {
            if marks.isEmpty {
                panelMessage("没有高亮或笔记", detail: "划选正文后可添加高亮或笔记。", symbol: "highlighter")
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(marks) { mark in
                            panelRow(document.selectedExcerpt(offset: mark.offset, length: mark.length),
                                     detail: percentage(mark.offset, in: document),
                                     subtitle: mark.note.isEmpty ? nil : mark.note,
                                     active: false) {
                                go(to: mark.offset)
                            }
                            .contextMenu {
                                Button("编辑笔记") { editingMark = mark }
                                Button("删除标注", role: .destructive) {
                                    library.setReaderMark(mark, for: book.id, removing: true)
                                }
                            }
                        }
                    }
                    .padding(9)
                }
            }
        }
    }

    private func markEditor(_ mark: ReaderMark, in document: TextDocument) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("阅读笔记").font(.headline)
            Text(document.selectedExcerpt(offset: mark.offset, length: mark.length))
                .lineLimit(3)
                .foregroundStyle(.secondary)
            TextEditor(text: Binding(
                get: { editingMark?.note ?? "" },
                set: { editingMark?.note = $0 }
            ))
            .accessibilityLabel("笔记内容")
            .frame(height: 100)
            HStack {
                Spacer()
                Button("取消") { editingMark = nil }
                    .keyboardShortcut(.cancelAction)
                Button("保存笔记") {
                    guard let updated = editingMark else { return }
                    library.setReaderMark(updated, for: book.id)
                    editingMark = nil
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 360)
    }

    private func addMark(_ range: Range<Int>, color: ReaderMarkColor?) {
        let mark = ReaderMark(id: UUID(), offset: range.lowerBound, length: range.count,
                              color: color ?? .yellow, note: "")
        if color == nil {
            editingMark = mark
        } else {
            library.setReaderMark(mark, for: book.id)
        }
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
            Divider()
            Toggle("显示顶部工具栏", isOn: $topBarVisible)
                .onChange(of: topBarVisible) { _, visible in
                    if !visible { settingsVisible = false }
                }
            Toggle("显示底部进度栏", isOn: $bottomBarVisible)
        }
        .padding(17)
        .frame(width: 330)
        .foregroundStyle(Color.primary)
    }

    private func statusBar(_ document: TextDocument) -> some View {
        HStack(spacing: 10) {
            let paged = mode == .paged
            let location = paged ? position.page : document.chapterIndex(at: position.offset) + 1
            let count = paged ? position.pages : document.chapters.count
            let unit = paged ? "页" : "章"

            icon("chevron.left", "上一" + unit) {
                stepLocation(-1, from: location, in: document)
            }
            .disabled(location <= 1)
            TextField(paged ? "页码" : "章号", text: $locationDraft)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 56)
                .focused($locationFocused)
                .onSubmit {
                    submitLocation(current: location, count: count, in: document)
                }
                .onChange(of: locationFocused) { _, focused in
                    if !focused { locationDraft = String(location) }
                }
                .onChange(of: location, initial: true) { _, current in
                    if !locationFocused { locationDraft = String(current) }
                }
                .accessibilityLabel(paged ? "跳到页码" : "跳到章号")
            Text("/ \(count)")
                .monospacedDigit()
                .fixedSize()
                .accessibilityLabel("共 \(count) \(unit)")
            icon("chevron.right", "下一" + unit) {
                stepLocation(1, from: location, in: document)
            }
            .disabled(location >= count)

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
        .frame(height: statusBarHeight)
        .background(theme.panel)
    }

    private func percentage(_ offset: Int, in document: TextDocument) -> String {
        readingFraction(offset, in: document).formatted(.percent.precision(.fractionLength(0)))
    }

    private func readingFraction(_ offset: Int, in document: TextDocument) -> Double {
        min(1, max(0, Double(offset) / Double(max(1, document.length - 1))))
    }

    private func compactChapter(_ document: TextDocument) -> some View {
        Text(document.chapter(at: position.offset).title)
            .font(.caption)
            .lineLimit(1)
            .foregroundStyle(theme.ink.opacity(0.66))
            .frame(maxWidth: mode == .scroll ? CGFloat(width) : .infinity, alignment: .leading)
            .padding(.horizontal, 36)
            .frame(maxWidth: .infinity, minHeight: topInset, alignment: .center)
            .padding(.horizontal, readingColumnInset)
            .offset(x: readingColumnOffset)
            .animation(readingColumnAnimation, value: directoryVisible)
    }

    private func compactProgress(_ document: TextDocument) -> some View {
        let progress = percentage(position.offset, in: document)
        let label = mode == .paged ? "\(position.page) / \(position.pages) · \(progress)" : progress
        return VStack(alignment: .trailing, spacing: 8) {
            Text(label)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(theme.ink.opacity(0.68))
                .padding(.horizontal, 20)
            GeometryReader { geometry in
                Rectangle().fill(theme.ink.opacity(0.12))
                    .overlay(alignment: .leading) {
                        Rectangle().fill(theme.accent.opacity(0.72))
                            .frame(width: geometry.size.width * readingFraction(position.offset, in: document))
                    }
            }
            .frame(height: 2)
            .accessibilityHidden(true)
        }
        .padding(.bottom, 7)
        .padding(.horizontal, readingColumnInset)
        .offset(x: readingColumnOffset)
        .animation(readingColumnAnimation, value: directoryVisible)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("阅读进度")
        .accessibilityValue(label)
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
        panel = .search
        directoryVisible = true
        if let text { query = text }
        Task { @MainActor in
            await Task.yield()
            searchFocused = true
        }
    }

    private func stepLocation(_ direction: Int, from location: Int, in document: TextDocument) {
        if mode == .paged { turn = ReaderTurn(direction: direction) }
        else { go(to: document.chapters[location + direction - 1].id) }
    }

    private func submitLocation(current: Int, count: Int, in document: TextDocument) {
        if let location = Int(locationDraft.trimmingCharacters(in: .whitespaces)), (1...count).contains(location) {
            if mode == .paged { turn = ReaderTurn(page: location) }
            else { go(to: document.chapters[location - 1].id) }
        }
        locationFocused = false
        locationDraft = String(current)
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

#if os(iOS)
import SwiftUI
import UIKit

struct MobileReaderView: View {
    let book: Book
    let library: Library
    let opening: MobileBookOpening
    let readerWarmup: ReaderWarmup
    let onClose: () -> Void

    @AppStorage("MobileReaderTheme") private var theme = ReaderTheme.sand
    @AppStorage("ReaderFontSize") private var fontSize = 21.0
    @AppStorage("MobileReaderMode") private var mode = ReaderMode.scroll
    @AppStorage("MobileReaderFont") private var font = ReaderFont.standard
    @AppStorage("MobileReaderLocalFont") private var localFont = ""
    @AppStorage("MobileReaderBold") private var bold = false
    @AppStorage("MobileReaderLeading") private var leading = 1.75
    @AppStorage("MobileReaderWidth") private var width = 800
    @AppStorage("MobileReaderSpread") private var spread = ReaderSpread.auto
    @AppStorage("MobileReaderTextSelection") private var allowsSelection = true
    @ScaledMetric(relativeTo: .caption2) private var swatchRowHeight = 54.0

    @State private var readerReady = false
    @State private var rendererAttempt = 0
    @State private var position = ReaderPosition(offset: 0, page: 1, pages: 1, userInitiated: false)
    @State private var jump: ReaderJump?
    @State private var turn: ReaderTurn?
    @State private var interacted = false
    @State private var showsControls = false
    @State private var showsAppearance = false
    @State private var sheet: Sheet?
    @State private var query = ""
    @State private var rendererError: String?
    @State private var sliderValue: Double?
    @State private var contentsTab = MobileReaderContents.Tab.chapters

    private enum Sheet: String, Identifiable {
        case contents, typography
        var id: Self { self }
    }

    private var bookmarks: [Bookmark] { library.bookmarks(for: book.id) }
    private var currentBookmark: Bookmark? { bookmarks.first { $0.offset == position.offset } }
    private var document: TextDocument? { opening.document }
    private var failure: String? { rendererError ?? opening.failure }
    private var layout: ReaderLayout {
        ReaderLayout(colors: theme.webColors, paged: mode == .paged, spread: spread.rawValue,
                     selection: allowsSelection ? "system" : "disabled", width: width,
                     family: font.css(localName: localFont), size: fontSize, bold: bold,
                     leading: leading, mobile: true)
    }

    var body: some View {
        Group {
            if let failure {
                ContentUnavailableView {
                    Label("无法打开书籍", systemImage: "book.closed")
                } description: {
                    Text(failure)
                } actions: {
                    Button("重试") {
                        rendererError = nil
                        readerReady = false
                        rendererAttempt = 0
                        jump = nil
                        readerWarmup.discard()
                        if document == nil { opening.start() }
                    }
                }
            } else {
                reader(document)
                    .overlay {
                        if !readerReady {
                            BookLoadingView(downloading: opening.isDownloading, progress: opening.downloadProgress,
                                            onCancel: onClose,
                                            localMessage: document == nil ? "正在读取文件…" : "正在显示正文…",
                                            title: book.title)
                                .background(theme.paper)
                        }
                    }
            }
        }
        .background(theme.paper.ignoresSafeArea())
        .foregroundStyle(theme.ink)
        .tint(theme.accent)
        .environment(\.colorScheme, theme.colorScheme)
        .toolbar(.hidden, for: .navigationBar)
        .overlay(alignment: .topLeading) {
            if !readerReady || failure != nil {
                Button("书架", systemImage: "chevron.left", action: onClose).padding(16)
            }
        }
        .accessibilityAction(.escape, onClose)
        .task(id: document != nil && !readerReady && failure == nil ? rendererAttempt : nil) {
            await checkRendererTimeout()
        }
        .onChange(of: book.progress) { _, progress in
            if document != nil, !interacted, let offset = progress?.offset, offset != position.offset {
                jump = ReaderJump(offset: offset)
            }
        }
        .sheet(item: $sheet) { shown in
            if let document {
                switch shown {
                case .contents:
                    MobileReaderContents(document: document, offset: position.offset, bookmarks: bookmarks,
                                         query: $query, initialTab: contentsTab, theme: theme,
                                         onJump: { offset, length in
                                             go(to: offset, matchLength: length)
                                             sheet = nil
                                         },
                                         onRemove: { bookmark in
                                             library.setBookmark(for: book.id, offset: bookmark.offset,
                                                                 excerpt: bookmark.excerpt, isDeleted: true)
                                         })
                case .typography:
                    typography
                }
            }
        }
    }

    private func reader(_ document: TextDocument?) -> some View {
        let attempt = rendererAttempt
        return VStack(spacing: 0) {
            readingStatus(document, header: true)
            ReaderWebView(
                document: document, layout: layout, jump: jump ?? opening.initialJump,
                turn: turn, currentOffset: position.offset,
                onPosition: { if rendererAttempt == attempt { updatePosition($0) } },
                onSearch: { text in query = text; showContents(.search) },
                onError: { error in
                    if rendererAttempt == attempt { handleRendererError(error) }
                },
                onTap: {
                    if showsAppearance { setAppearanceVisible(false) }
                    else { setControlsVisible(true) }
                },
                onReady: {
                    guard rendererAttempt == attempt, failure == nil else { return }
                    readerReady = true
                    Task { await library.synchronize() }
                },
                warmup: attempt == 0 ? readerWarmup : nil
            )
            .id(attempt)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            readingStatus(document, header: false)
        }
        .overlay {
            if showsControls, let document {
                ZStack {
                    Color.black.opacity(theme.colorScheme == .dark ? 0.27 : 0.12)
                        .ignoresSafeArea()
                        .onTapGesture { setControlsVisible(false) }
                        .accessibilityHidden(true)
                    VStack(spacing: 0) {
                        readerHeader(document)
                        Spacer(minLength: 0)
                        VStack(spacing: 0) {
                            separator
                            progressControl(document)
                            toolbar(document)
                        }
                        .background(theme.paper.ignoresSafeArea(edges: .bottom))
                    }
                }
                .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if showsAppearance {
                appearancePanel
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .accessibilityAction(named: "显示阅读菜单") { setControlsVisible(true) }
        .foregroundStyle(theme.ink)
        .tint(theme.accent)
        .environment(\.colorScheme, theme.colorScheme)
    }

    private func readingStatus(_ document: TextDocument?, header: Bool) -> some View {
        HStack {
            if let document, readerReady {
                if header {
                    Text(document.chapter(at: position.offset).title)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                } else {
                    Spacer(minLength: 0)
                    if mode == .paged {
                        let segmented = position.hasPreviousSection || position.hasNextSection
                        Text(segmented ? "本段 \(position.page) / \(position.pages)" : "\(position.page) / \(position.pages)")
                            .accessibilityLabel(segmented ? "本段第 \(position.page) 页，共 \(position.pages) 页"
                                                : "第 \(position.page) 页，共 \(position.pages) 页")
                    } else {
                        let chapter = document.chapterIndex(at: position.offset) + 1
                        Text("\(chapter) / \(document.chapters.count) 章")
                            .accessibilityLabel("第 \(chapter) 章，共 \(document.chapters.count) 章")
                    }
                }
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(theme.ink.opacity(0.58))
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: header ? 22 : 16)
        .opacity(showsControls || showsAppearance ? 0 : 1)
        .accessibilityHidden(showsControls || showsAppearance)
        .allowsHitTesting(false)
    }

    private func readerHeader(_ document: TextDocument) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                icon("chevron.left", "返回书架", action: onClose)
                Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 0)
                icon("xmark", "收起阅读菜单") { setControlsVisible(false) }
            }
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(document.chapter(at: position.offset).title).font(.footnote).lineLimit(1)
                    ReadingSyncButton(book: book, library: library)
                }
                Spacer(minLength: 10)
                Picker("阅读模式", selection: $mode) {
                    ForEach(ReaderMode.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 128)
            }
            .padding(.bottom, 9)
        }
        .padding(.horizontal, 15)
        .background(theme.paper.ignoresSafeArea(edges: .top))
    }

    private func setControlsVisible(_ visible: Bool) {
        withAnimation(.easeInOut(duration: 0.16)) {
            if visible { showsAppearance = false }
            showsControls = visible
        }
    }

    private func setAppearanceVisible(_ visible: Bool) {
        withAnimation(.easeInOut(duration: 0.18)) {
            showsControls = false
            showsAppearance = visible
        }
    }

    private var separator: some View {
        Rectangle().fill(theme.ink.opacity(0.12)).frame(height: 1)
    }

    private func progressControl(_ document: TextDocument) -> some View {
        HStack(spacing: 8) {
            if mode == .paged {
                icon("chevron.left", "上一页") { turn = ReaderTurn(direction: -1) }
                    .disabled(position.page <= 1 && !position.hasPreviousSection)
                let segmented = position.hasPreviousSection || position.hasNextSection
                Text(segmented ? "本段 \(position.page) / \(position.pages)" : "\(position.page) / \(position.pages)")
                    .font(.caption.monospacedDigit())
                    .fixedSize()
                    .accessibilityLabel(segmented ? "本段第 \(position.page) 页，共 \(position.pages) 页"
                                        : "第 \(position.page) 页，共 \(position.pages) 页")
                icon("chevron.right", "下一页") { turn = ReaderTurn(direction: 1) }
                    .disabled(position.page >= position.pages && !position.hasNextSection)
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
            .accessibilityLabel("阅读进度")
            .padding(.leading, mode == .scroll ? 5 : 0)
            Text(percentage(sliderValue.map { Int($0) } ?? position.offset, in: document))
                .font(.caption.monospacedDigit())
                .frame(minWidth: 36, alignment: .trailing)
        }
        .padding(.horizontal, 13)
        .frame(minHeight: 42)
        .background(theme.paper)
    }

    private func toolbar(_ document: TextDocument) -> some View {
        HStack(spacing: 0) {
            tool("list.bullet.indent", "目录") { showContents(.chapters) }
            tool("magnifyingglass", "搜索") { showContents(.search) }
            tool(currentBookmark == nil ? "bookmark" : "bookmark.fill",
                 currentBookmark == nil ? "加书签" : "移除书签") {
                let offset = position.offset
                library.setBookmark(for: book.id, offset: offset, excerpt: document.excerpt(at: offset),
                                    isDeleted: currentBookmark != nil)
            }
            .contextMenu {
                Button("查看书签", systemImage: "book.closed") { showContents(.bookmarks) }
            }
            tool("textformat.size", "外观") { setAppearanceVisible(true) }
            tool("arrow.up.left.and.arrow.down.right", "沉浸") { setControlsVisible(false) }
        }
        .padding(.horizontal, 8)
        .padding(.top, 3)
        .background(theme.panel.opacity(0.6).ignoresSafeArea(edges: .bottom))
    }

    private func tool(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                Text(label).font(.system(size: 10, weight: .medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 49)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func icon(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.footnote.weight(.semibold))
                .frame(width: 40, height: 42)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var appearancePanel: some View {
        VStack(spacing: 10) {
            HStack {
                Text("阅读外观").font(.subheadline.weight(.semibold))
                Spacer()
                Button("完成") { setAppearanceVisible(false) }
                    .font(.subheadline.weight(.semibold))
            }
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(ReaderTheme.allCases) { choice in
                        Button { theme = choice } label: {
                            VStack(spacing: 4) {
                                Circle().fill(choice.paper)
                                    .overlay { Circle().strokeBorder(choice.accent, lineWidth: theme == choice ? 2 : 1) }
                                    .overlay {
                                        if theme == choice {
                                            Image(systemName: "checkmark").font(.caption.bold())
                                                .foregroundStyle(choice.accent)
                                        }
                                    }
                                    .frame(width: 28, height: 28)
                                Text(choice.name).font(.caption2)
                            }
                            .frame(minWidth: 43, minHeight: 49)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(choice.name)
                        .accessibilityAddTraits(theme == choice ? .isSelected : [])
                    }
                }
            }
            .scrollIndicators(.hidden)
            .frame(height: swatchRowHeight)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    fontSizeControls
                    Spacer(minLength: 0)
                    moreTypographyButton
                }
                VStack(alignment: .leading, spacing: 4) {
                    fontSizeControls
                    moreTypographyButton
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .font(.subheadline)
        }
        .foregroundStyle(theme.ink)
        .tint(theme.accent)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: 470)
        .background(theme.panel, in: .rect(cornerRadius: 16))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 3)
        .padding(.horizontal, 12)
        .padding(.bottom, 5)
        .accessibilityElement(children: .contain)
    }

    private var fontSizeControls: some View {
        HStack(spacing: 9) {
            Text("字号 \(Int(fontSize))")
                .monospacedDigit()
                .fixedSize()
            HStack(spacing: 0) {
                icon("minus", "减小字号") { fontSize = max(14, fontSize - 1) }
                    .disabled(fontSize <= 14)
                Rectangle().fill(theme.ink.opacity(0.15)).frame(width: 1, height: 20)
                icon("plus", "增大字号") { fontSize = min(42, fontSize + 1) }
                    .disabled(fontSize >= 42)
            }
            .background(theme.ink.opacity(0.09), in: Capsule())
        }
    }

    private var moreTypographyButton: some View {
        Button("更多排版") {
            setAppearanceVisible(false)
            sheet = .typography
        }
        .fixedSize()
        .frame(minHeight: 44)
    }

    private var typography: some View {
        NavigationStack {
            Form {
                Section("排版") {
                    Picker("字体", selection: $font) {
                        ForEach(ReaderFont.allCases) { choice in Text(choice.name).tag(choice) }
                    }
                    if font == .local {
                        Picker("本机字体", selection: $localFont) {
                            Text("系统默认").tag("")
                            ForEach(UIFont.familyNames.sorted(), id: \.self) { Text($0).tag($0) }
                        }
                    }
                    Toggle("文字加粗", isOn: $bold)
                    Picker("行间距", selection: $leading) {
                        ForEach([1.0, 1.2, 1.5, 1.75, 2.0], id: \.self) { Text($0.formatted()).tag($0) }
                    }
                    Picker("滚动阅读最大宽度", selection: $width) {
                        ForEach([800, 1000, 1200, 1400], id: \.self) { Text(String($0)).tag($0) }
                    }
                    Picker("翻页版式", selection: $spread) {
                        ForEach(ReaderSpread.allCases) { choice in Text(choice.name).tag(choice) }
                    }
                }
                Section("操作") {
                    Toggle("允许长按划选文字", isOn: $allowsSelection)
                }
            }
            .navigationTitle("更多排版")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { sheet = nil } }
            }
        }
        .tint(theme.accent)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func percentage(_ offset: Int, in document: TextDocument) -> String {
        let fraction = Double(offset) / Double(max(1, document.length - 1))
        return min(1, max(0, fraction)).formatted(.percent.precision(.fractionLength(0)))
    }

    private func showContents(_ tab: MobileReaderContents.Tab) {
        contentsTab = tab
        sheet = .contents
    }

    private func updatePosition(_ update: ReaderPosition) {
        position = update
        if update.userInitiated {
            interacted = true
            library.savePosition(update.offset, for: book.id)
        }
    }

    private func go(to offset: Int, matchLength: Int = 0) {
        interacted = true
        jump = ReaderJump(offset: offset, matchLength: matchLength)
        library.savePosition(offset, for: book.id)
    }

    private func checkRendererTimeout() async {
        guard document != nil, !readerReady, failure == nil else { return }
        let attempt = rendererAttempt
        do { try await Task.sleep(for: .seconds(attempt == 0 ? 2.5 : 6)) } catch { return }
        guard !Task.isCancelled, rendererAttempt == attempt, !readerReady, failure == nil else { return }
        handleRendererError("正文加载超时，请重试。")
    }

    private func handleRendererError(_ message: String) {
        if document != nil, !readerReady, rendererAttempt == 0 {
            // Start a fresh web view while keeping the decoded book and its saved position.
            readerWarmup.discard()
            rendererAttempt = 1
        } else {
            rendererError = message
        }
    }
}
#endif

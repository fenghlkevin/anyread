import SwiftUI
import WebKit

#if os(macOS)
import AppKit
typealias ReaderRepresentable = NSViewRepresentable

#else
import UIKit
typealias ReaderRepresentable = UIViewRepresentable
#endif

struct ReaderPosition {
    let offset: Int
    let page: Int
    let pages: Int
    let userInitiated: Bool
    var hasPreviousSection = false
    var hasNextSection = false
}

struct ReaderJump: Equatable {
    let id = UUID()
    let offset: Int
    var matchLength = 0
}

struct ReaderTurn: Equatable {
    let id = UUID()
    enum Target: Equatable {
        case relative(Int)
        case page(Int)
    }

    let target: Target

    init(direction: Int) { target = .relative(direction) }
    init(page: Int) { target = .page(page) }
}

struct ReaderLayout: Equatable, Encodable {
    let colors: [String: String]
    let paged: Bool
    let spread: String
    let selection: String
    let width: Int
    let family: String
    let size: Double
    let bold: Bool
    let leading: Double
    var mobile = false
}

struct ReaderWebView: ReaderRepresentable {
    let document: TextDocument?
    let layout: ReaderLayout
    let jump: ReaderJump
    let turn: ReaderTurn?
    let currentOffset: Int
    let onPosition: (ReaderPosition) -> Void
    let onSearch: (String) -> Void
    let onError: (String) -> Void
    var onTap: (() -> Void)?
    var onReady: (() -> Void)?
    var warmup: ReaderWarmup?
    var marks: [ReaderMark] = []
    var onMark: ((Range<Int>, ReaderMarkColor?) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    #if os(macOS)
    func makeNSView(context: Context) -> ReaderSurface {
        ReaderSurface(webView: acquireWebView(context.coordinator))
    }

    func updateNSView(_ surface: ReaderSurface, context: Context) {
        if let hex = layout.colors["paper"], let rgb = UInt32(hex.dropFirst(), radix: 16),
           context.coordinator.paperColor != hex {
            surface.setPaperColor(NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                                         green: CGFloat((rgb >> 8) & 255) / 255,
                                         blue: CGFloat(rgb & 255) / 255, alpha: 1))
            context.coordinator.paperColor = hex
        }
        context.coordinator.parent = self
        context.coordinator.update(surface.webView)
    }

    static func dismantleNSView(_ surface: ReaderSurface, coordinator: Coordinator) {
        coordinator.detach(from: surface.webView)
        surface.webView.stopLoading()
    }
    #else
    func makeUIView(context: Context) -> WKWebView {
        acquireWebView(context.coordinator)
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.update(webView)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        let canRecycle = coordinator.isShellReady
        coordinator.detach(from: webView)
        if canRecycle, let warmup = coordinator.parent.warmup {
            warmup.recycle(webView, imageScheme: coordinator.imageScheme)
        } else {
            webView.stopLoading()
        }
    }
    #endif

    private func acquireWebView(_ coordinator: Coordinator) -> WKWebView {
        guard let shell = warmup?.take() else { return makeWebView(coordinator) }
        coordinator.imageScheme = shell.imageScheme
        attach(shell.view, to: coordinator)
        if shell.isReady { coordinator.markShellReady() }
        return shell.view
    }

    private func makeWebView(_ coordinator: Coordinator) -> WKWebView {
        let webView = Self.makeShell(imageScheme: coordinator.imageScheme)
        attach(webView, to: coordinator)
        if !Self.loadShell(in: webView) {
            Task { @MainActor in onError("找不到阅读器资源。") }
        }
        return webView
    }

    private func attach(_ webView: WKWebView, to coordinator: Coordinator) {
        webView.configuration.userContentController.add(coordinator, name: "reader")
        webView.navigationDelegate = coordinator
    }

    fileprivate static func makeShell(imageScheme: ReaderImageScheme) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(imageScheme, forURLScheme: "anyread-image")
        let webView = WKWebView(frame: .zero, configuration: config)
        #if os(iOS)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        #endif
        return webView
    }

    @discardableResult
    fileprivate static func loadShell(in view: WKWebView) -> Bool {
        guard let html = bundledReaderHTML else { return false }
        view.loadHTMLString(html, baseURL: nil)
        return true
    }

    private static let bundledReaderHTML = Bundle.main.url(forResource: "Reader", withExtension: "html")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: ReaderWebView
        var paperColor: String?
        var imageScheme = ReaderImageScheme()
        private var ready = false
        private var attached = true
        private let bookSession = UUID().uuidString
        private var didReportPosition = false
        private var startupCheck: Task<Void, Never>?
        private var lastLayout: ReaderLayout?
        private var lastJump: ReaderJump?
        private var lastTurn: ReaderTurn?
        private var loadedRange: Range<Int>?
        private var loadedDisplay: TextDocument.DisplayRange?
        private var loadingContent = false
        private var lastMarks: [ReaderMark] = []
        private var windowRequest: Int?
        private var pageRequest: Int?

        init(parent: ReaderWebView) { self.parent = parent }

        var isShellReady: Bool { ready }

        func markShellReady() { ready = true }

        func detach(from webView: WKWebView) {
            attached = false
            startupCheck?.cancel()
            startupCheck = nil
            webView.navigationDelegate = nil
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "reader")
            imageScheme.clear()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            markShellReady()
            update(webView)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            if attached { parent.onError(error.localizedDescription) }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if attached { parent.onError(error.localizedDescription) }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            ready = false
            if attached { parent.onError("阅读器已退出。") }
        }

        func update(_ webView: WKWebView) {
            guard attached, let document = parent.document else { return }
            if !didReportPosition && startupCheck == nil { checkStartup(in: webView) }
            guard ready, !loadingContent else { return }
            if lastMarks != parent.marks {
                lastMarks = parent.marks
                let marks: [[String: Any]] = lastMarks.map {
                    ["start": $0.offset, "end": $0.offset + $0.length, "color": $0.color.rawValue]
                }
                webView.callAsyncJavaScript("window.reader.setMarks(marks)", arguments: ["marks": marks],
                                            in: nil, in: .page, completionHandler: nil)
            }
            let newJump = lastJump != parent.jump
            let layoutChanged = lastLayout != parent.layout
            let offset = newJump ? parent.jump.offset : parent.currentOffset
            let matchLength = offset == parent.jump.offset ? parent.jump.matchLength : 0
            let display = displayRange(length: document.length)
            let fullRange = 0..<document.length
            let turnOffset = pageRequest
            pageRequest = nil
            let requestedOffset = windowRequest
            windowRequest = nil
            let targetAvailable = loadedRange == fullRange || (loadedRange?.contains(offset) == true
                && offset + matchLength <= (loadedRange?.upperBound ?? 0))
            let needsContent = loadedRange == nil || display != loadedDisplay
                || (newJump && !targetAvailable)

            if needsContent {
                loadContent(document, around: offset, display: display, matchLength: matchLength, in: webView)
                return
            }
            if !newJump, let turnOffset, case .pages = display {
                loadContent(document, around: turnOffset, display: display, matchLength: 0, pageTurn: true, in: webView)
                return
            }
            if !newJump, let requestedOffset, case .scrolling = display {
                loadContent(document, around: requestedOffset, display: display, matchLength: matchLength,
                            scrolling: true, in: webView)
                return
            }

            if layoutChanged {
                if let settings = encodedLayout(webView) {
                    webView.callAsyncJavaScript(
                        "window.reader.apply(settings, offset, matchLength)",
                        arguments: ["settings": settings, "offset": offset, "matchLength": matchLength],
                        in: nil, in: .page, completionHandler: nil
                    )
                }
                lastLayout = parent.layout
            } else if newJump {
                webView.callAsyncJavaScript(
                    "window.reader.jump(offset, matchLength)",
                    arguments: ["offset": parent.jump.offset, "matchLength": parent.jump.matchLength],
                    in: nil, in: .page, completionHandler: nil
                )
            }
            lastJump = parent.jump
            if let turn = parent.turn, lastTurn != turn {
                switch turn.target {
                case .relative(let direction):
                    webView.callAsyncJavaScript(
                        "window.reader.turn(direction)",
                        arguments: ["direction": direction], in: nil, in: .page, completionHandler: nil
                    )
                case .page(let page):
                    webView.callAsyncJavaScript(
                        "window.reader.goToPage(page)",
                        arguments: ["page": page - 1], in: nil, in: .page, completionHandler: nil
                    )
                }
                lastTurn = turn
            }
        }

        private func checkStartup(in webView: WKWebView) {
            startupCheck = Task { [weak self, weak webView] in
                for _ in 0..<8 {
                    do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
                    guard let self, let webView, attached, !didReportPosition else { return }
                    let result = try? await webView.callAsyncJavaScript(
                        "return window.reader ? {position: window.reader.firstPosition()} : null",
                        arguments: [:], in: nil, contentWorld: .page
                    )
                    guard !Task.isCancelled, attached, !didReportPosition,
                          let state = result as? [String: Any] else { continue }
                    if !ready {
                        markShellReady()
                        update(webView)
                    }
                    if let position = state["position"] as? [String: Any] { receivePosition(position) }
                }
            }
        }

        private func encodedLayout(_ webView: WKWebView) -> Any? {
            #if os(iOS)
            webView.configuration.preferences.isTextInteractionEnabled = parent.layout.selection != "disabled"
            #endif
            guard let data = try? JSONEncoder().encode(parent.layout) else { return nil }
            return try? JSONSerialization.jsonObject(with: data)
        }

        private func displayRange(length: Int) -> TextDocument.DisplayRange {
            if parent.layout.paged {
                return parent.layout.mobile && length > 32_000 ? .pages(width: 28_000) : .whole
            }
            if parent.layout.mobile {
                return length > 48_000 ? .scrolling(width: 32_000) : .whole
            }
            return length > 120_000 ? .scrolling(width: 56_000) : .whole
        }

        private func loadContent(_ document: TextDocument, around offset: Int, display: TextDocument.DisplayRange,
                                 matchLength: Int, scrolling: Bool = false, pageTurn: Bool = false,
                                 in webView: WKWebView) {
            if loadedRange == nil { imageScheme.configure(for: document, session: bookSession) }
            let content = document.readerWindow(around: offset, display: display)
            let script: String
            var arguments: [String: Any] = [
                "text": content.text, "headings": content.headings,
                "start": content.range.lowerBound, "length": document.length, "offset": offset,
                "illustrations": content.illustrations
            ]
            if scrolling {
                script = "window.reader.replaceWindow(text, headings, start, length, offset, illustrations)"
            } else {
                guard let settings = encodedLayout(webView) else { return }
                arguments["settings"] = settings
                arguments["matchLength"] = matchLength
                arguments["pageTurn"] = pageTurn
                arguments["bookSession"] = bookSession
                script = """
                    window.reader.open(text, headings, start, length, illustrations, bookSession);
                    return window.reader.apply(settings, offset, matchLength, pageTurn) ?? null;
                    """
                lastLayout = parent.layout
                lastJump = parent.jump
            }
            loadingContent = true
            webView.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { [weak self, weak webView] result in
                guard let self, let webView, attached else { return }
                loadingContent = false
                switch result {
                case .success(let value):
                    loadedRange = content.range
                    loadedDisplay = display
                    if !didReportPosition, let position = value as? [String: Any] {
                        receivePosition(position)
                    }
                    update(webView)
                case .failure(let error):
                    parent.onError(error.localizedDescription)
                }
            }
        }

        private func receivePosition(_ body: [String: Any]) {
            guard body["bookSession"] as? String == bookSession,
                  let offset = body["offset"] as? Int, let page = body["page"] as? Int,
                  let pages = body["pages"] as? Int, let user = body["user"] as? Bool else { return }
            parent.onPosition(ReaderPosition(offset: offset, page: page, pages: pages, userInitiated: user,
                                             hasPreviousSection: body["previousSection"] as? Bool ?? false,
                                             hasNextSection: body["nextSection"] as? Bool ?? false))
            if !didReportPosition {
                didReportPosition = true
                startupCheck?.cancel()
                startupCheck = nil
                parent.onReady?()
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard attached, message.frameInfo.isMainFrame, let body = message.body as? [String: Any],
                  body["bookSession"] as? String == bookSession,
                  let type = body["type"] as? String else { return }
            switch type {
            case "position":
                receivePosition(body)
            case "readerWindow":
                guard let offset = body["offset"] as? Int, let webView = message.webView else { return }
                windowRequest = offset
                update(webView)
            case "readerPage":
                guard let offset = body["offset"] as? Int, let webView = message.webView else { return }
                pageRequest = offset
                update(webView)
            case "copy":
                guard let text = body["text"] as? String else { return }
                #if os(macOS)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                #else
                UIPasteboard.general.string = text
                #endif
            case "tap":
                parent.onTap?()
            case "find":
                if let text = body["text"] as? String { parent.onSearch(text) }
            case "mark":
                guard let start = body["start"] as? Int, let end = body["end"] as? Int,
                      let document = parent.document, start >= 0, end > start, end <= document.length else { return }
                let color = (body["color"] as? String).flatMap(ReaderMarkColor.init(rawValue:))
                parent.onMark?(start..<end, color)
            default:
                break
            }
        }
    }
}

@MainActor
final class ReaderWarmup: NSObject, WKNavigationDelegate {
    struct Shell {
        let view: WKWebView
        let imageScheme: ReaderImageScheme
        var isReady = false
    }

    private var shell: Shell?
    #if os(iOS)
    private var resettingView: WKWebView?
    private var acceptsRecycling = true
    #endif

    func prepare() {
        #if os(iOS)
        acceptsRecycling = true
        guard resettingView == nil else { return }
        #endif
        guard shell == nil else { return }
        let images = ReaderImageScheme()
        let view = ReaderWebView.makeShell(imageScheme: images)
        view.navigationDelegate = self
        shell = Shell(view: view, imageScheme: images)
        if !ReaderWebView.loadShell(in: view) { discard() }
    }

    func take() -> Shell? {
        defer { shell = nil }
        return shell
    }

    func discard() {
        shell?.view.stopLoading()
        shell = nil
        #if os(iOS)
        acceptsRecycling = false
        resettingView?.stopLoading()
        resettingView = nil
        #endif
    }

    #if os(iOS)
    func recycle(_ view: WKWebView, imageScheme: ReaderImageScheme) {
        guard acceptsRecycling else { view.stopLoading(); return }
        resettingView?.stopLoading()
        resettingView = view
        view.navigationDelegate = self
        view.evaluateJavaScript("window.reader.clear()") { [weak self, weak view] _, error in
            guard let self, let view, resettingView === view else { return }
            resettingView = nil
            guard error == nil else { return }
            shell?.view.stopLoading()
            shell = Shell(view: view, imageScheme: imageScheme, isReady: true)
        }
    }
    #endif

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if shell?.view === webView { shell?.isReady = true }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        if shell?.view === webView { discard() }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if shell?.view === webView { discard() }
    }
}

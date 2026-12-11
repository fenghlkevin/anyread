#if os(macOS)
import AppKit
import WebKit

final class ReaderSurface: NSView {
    let webView: WKWebView

    private enum ResizePhase {
        case idle, dragging, settling
    }

    private let cover = NSImageView()
    private var phase = ResizePhase.idle
    private var generation = 0
    private var revealTimeout: Task<Void, Never>?
    private var refreshScheduled = false

    init(webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        layerContentsRedrawPolicy = .duringViewResize
        autoresizesSubviews = false
        addSubview(webView)
        cover.wantsLayer = true
        cover.clipsToBounds = true
        cover.imageAlignment = .alignTopLeft
        cover.imageScaling = .scaleNone
        cover.isHidden = true
        cover.setAccessibilityElement(false)
        addSubview(cover, positioned: .above, relativeTo: webView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(webView:)") }

    override var isFlipped: Bool { true }
    override var preservesContentDuringLiveResize: Bool { false }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        cover.frame = bounds
        if phase == .idle { fitWebView() }
    }

    override func layout() {
        super.layout()
        if phase == .idle { fitWebView() }
    }

    override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        generation += 1
        phase = .dragging
        revealTimeout?.cancel()

        // Keep WebKit at its last presented size while the window exposes more paper.
        guard cover.image == nil, !webView.bounds.isEmpty else { return }
        let revision = generation
        let oldFrame = webView.frame
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = false
        webView.takeSnapshot(with: config) { [weak self] image, _ in
            guard let self, let image, generation == revision, phase == .dragging,
                  webView.frame == oldFrame else { return }
            cover.image = image
            cover.isHidden = false
        }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        if phase == .dragging { settleResize() }
    }

    func setPaperColor(_ color: NSColor) {
        layer?.backgroundColor = color.cgColor
        cover.layer?.backgroundColor = color.cgColor
        webView.underPageBackgroundColor = color
    }

    private func settleResize() {
        phase = .settling
        layoutSubtreeIfNeeded()
        let revision = generation
        guard webView.frame != bounds, !bounds.isEmpty else {
            revealWebView(revision)
            return
        }

        // Keep the old frame covered until WebKit has drawn at the new size.
        cover.isHidden = false
        fitWebView()
        webView.callAsyncJavaScript("window.reader?.resize()", arguments: [:], in: nil, in: .page) {
            [weak self] _ in
            guard let self, generation == revision, phase == .settling else { return }
            let config = WKSnapshotConfiguration()
            config.afterScreenUpdates = true
            webView.takeSnapshot(with: config) { [weak self] image, _ in
                if image != nil { self?.revealWebView(revision) }
            }
        }

        // A loading or unresponsive web process must not leave the cover on screen.
        revealTimeout?.cancel()
        revealTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
            self?.revealWebView(revision)
        }
    }

    private func revealWebView(_ revision: Int) {
        guard generation == revision, phase == .settling else { return }
        revealTimeout?.cancel()
        revealTimeout = nil
        if webView.frame != bounds, !bounds.isEmpty {
            generation += 1
            settleResize()
            return
        }
        phase = .idle
        cover.isHidden = true
        cover.image = nil
    }

    private func fitWebView() {
        guard webView.frame != bounds else { return }
        webView.frame = bounds
        webView.prepareContent(in: webView.bounds)
        webView.needsDisplay = true
        if phase == .idle { scheduleReflow() }
    }

    private func scheduleReflow() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            refreshScheduled = false
            if phase == .idle {
                webView.evaluateJavaScript("window.reader?.resize()", completionHandler: nil)
            }
        }
    }
}
#endif

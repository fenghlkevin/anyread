import Foundation
import WebKit

@MainActor
final class ReaderImageScheme: NSObject, WKURLSchemeHandler {
    private var archive: URL?
    private var images: [Int: EPUBIllustration] = [:]
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var bookSession: String?

    func configure(for document: TextDocument, session: String) {
        bookSession = session
        archive = document.illustrationArchive
        images = document.illustrations
    }

    func clear() {
        bookSession = nil
        archive = nil
        images.removeAll()
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, url.host == "illustration",
              url.pathComponents.count == 3, url.pathComponents[1] == bookSession,
              let id = Int(url.lastPathComponent), let image = images[id], let archive else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let identifier = ObjectIdentifier(task)
        let source = archive
        let read = Task.detached(priority: .utility) { try EPUBFile.image(image, at: source) }
        tasks[identifier] = Task { [weak self] in
            let result = await withTaskCancellationHandler { await read.result } onCancel: { read.cancel() }
            guard let self, tasks.removeValue(forKey: identifier) != nil, !Task.isCancelled else { return }
            switch result {
            case .success(let data):
                task.didReceive(URLResponse(url: url, mimeType: image.mimeType,
                                            expectedContentLength: data.count, textEncodingName: nil))
                task.didReceive(data)
                task.didFinish()
            case .failure(let error):
                task.didFailWithError(error)
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        tasks.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }
}

#if os(iOS)
import Foundation
import Observation

@MainActor @Observable
final class MobileBookOpening {
    let book: Book
    private let library: Library
    private(set) var document: TextDocument?
    private(set) var initialJump: ReaderJump
    private(set) var downloadProgress: BookDownloadProgress?
    private(set) var isDownloading = false
    private(set) var failure: String?

    @ObservationIgnored private var openTask: Task<Void, Never>?
    @ObservationIgnored private var localDeadline: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    init(book: Book, library: Library) {
        self.book = book
        self.library = library
        initialJump = ReaderJump(offset: book.progress?.offset ?? 0)
    }

    func start() {
        failure = nil
        beginAttempt(retrying: false)
    }

    func cancel() {
        generation += 1
        openTask?.cancel()
        localDeadline?.cancel()
        openTask = nil
        localDeadline = nil
    }

    private func beginAttempt(retrying: Bool) {
        cancel()
        let attempt = generation
        let book = book
        let library = library
        isDownloading = !library.hasLocalCopy(of: book) && library.hasSync
        downloadProgress = nil
        if !isDownloading { startLocalDeadline(attempt: attempt, retrying: retrying) }

        openTask = Task { [weak self] in
            do {
                let (current, parsed) = try await library.openDocument(book, downloadProgress: { [weak self] progress in
                    guard let self, generation == attempt else { return }
                    downloadProgress = progress
                    if progress.isComplete, isDownloading {
                        isDownloading = false
                        startLocalDeadline(attempt: attempt, retrying: retrying)
                    }
                })
                guard let self, generation == attempt, !Task.isCancelled else { return }
                finishAttempt()
                initialJump = ReaderJump(offset: current.progress?.offset ?? 0)
                document = parsed
            } catch {
                guard let self, generation == attempt, !Task.isCancelled else { return }
                finishAttempt()
                failure = error.localizedDescription
            }
        }
    }

    private func startLocalDeadline(attempt: Int, retrying: Bool) {
        let timeout: Duration = book.format == .epub
            ? .seconds(retrying ? 30 : 12)
            : .seconds(retrying ? 12 : 5)
        localDeadline = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard let self, generation == attempt, document == nil else { return }
            if retrying {
                cancel()
                failure = "读取书籍超时，请重试。"
            } else {
                beginAttempt(retrying: true)
            }
        }
    }

    private func finishAttempt() {
        localDeadline?.cancel()
        localDeadline = nil
        openTask = nil
        isDownloading = false
    }
}
#endif

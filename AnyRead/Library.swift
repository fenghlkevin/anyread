import Foundation
import Observation

@MainActor @Observable
final class Library {
    private enum ProgressTransfer: Codable, Equatable {
        case awaitingUpload
        case uploaded(Date)
        case received(Date)
    }

    private struct State: Codable {
        var books: [Book] = []
        var pendingBooks: Set<String> = []
        var pendingProgress: Set<String> = []
        var bookmarks: [String: Bookmark]?
        var readerMarks: [Book.ID: [ReaderMark]]?
        var pendingBookmarks: Set<String>?
        var didQueueDriveMigration: Bool?
        var progressTransfers: [Book.ID: ProgressTransfer]?
        var shelfChanges: ShelfCollectionChanges?
        var shelfUploadPending: Bool?

        mutating func setProgressTransfer(_ transfer: ProgressTransfer, for id: Book.ID) {
            progressTransfers = progressTransfers ?? [:]
            progressTransfers?[id] = transfer
        }
    }

    private var state = State()
    private let directory: URL
    private let cloud: (any LibrarySyncStore)?
    private let driveContainerID: String?
    private var refreshTask: Task<Void, Never>?
    private var uploadTask: Task<Void, Never>?
    private var progressUploadErrors: [Book.ID: String] = [:]
    private var localBookIDs: Set<Book.ID> = []
    private var activeBookDownloads: [Book.ID: Int] = [:]
    @ObservationIgnored private var recentDocuments: [(id: Book.ID, title: String, document: TextDocument)] = []

    private var removedBookIDs: Set<Book.ID> { state.shelfChanges?.removedBookIDs ?? [] }

    var books: [Book] {
        let removed = removedBookIDs
        return state.books.filter { !removed.contains($0.id) }
            .map(displayedBook)
            .sorted { ($0.progress?.updatedAt ?? $0.addedAt) > ($1.progress?.updatedAt ?? $1.addedAt) }
    }

    private func displayedBook(_ book: Book) -> Book {
        guard let title = state.shelfChanges?.title(for: book.id) else { return book }
        var displayed = book
        displayed.title = title
        return displayed
    }

    private func currentBook(_ book: Book) -> Book {
        displayedBook(state.books.first(where: { $0.id == book.id }) ?? book)
    }

    private(set) var collections = ShelfCollections()
    var error: String?
    struct DriveNotice {
        let title: String
        let message: String
    }

    var driveNotice: DriveNotice?
    var canExportToICloudDrive: Bool { driveContainerID != nil }
    var hasSync: Bool { cloud != nil }
    private var lastSyncCheck: Date?

    var syncStatus: String {
        if cloud == nil { return "本地书库 · iCloud 未配置" }
        let removed = removedBookIDs
        if syncError != nil || progressUploadErrors.keys.contains(where: { !removed.contains($0) }) {
            return "iCloud 同步失败 · 点击重试"
        }
        let hasPendingBookmark = (state.pendingBookmarks ?? []).contains {
            guard let bookmark = state.bookmarks?[$0] else { return false }
            return !removed.contains(bookmark.bookID)
        }
        if !state.pendingBooks.subtracting(removed).isEmpty || !state.pendingProgress.subtracting(removed).isEmpty
            || hasPendingBookmark
            || (driveContainerID != nil && state.shelfUploadPending == true) {
            return "有更新待同步"
        }
        if state.progressTransfers?.contains(where: { !removed.contains($0.key) && $0.value == .awaitingUpload }) == true {
            return "等待 iCloud 上传进度"
        }
        if let lastSyncCheck { return "已检查 iCloud · \(Self.syncTime(lastSyncCheck))" }
        return "等待同步"
    }

    init() {
        let root = URL.applicationSupportDirectory.appending(path: "AnyRead", directoryHint: .isDirectory)
        directory = root
        let containerID = (Bundle.main.object(forInfoDictionaryKey: "AnyReadCloudContainer") as? String)
            .flatMap { $0.isEmpty ? nil : $0 }
        let driveContainers = Bundle.main.object(forInfoDictionaryKey: "NSUbiquitousContainers") as? [String: Any]
        driveContainerID = containerID.flatMap { driveContainers?[$0] != nil ? $0 : nil }
        if let driveContainerID {
            let key = "DriveSyncDeviceID"
            let deviceID = UserDefaults.standard.string(forKey: key).flatMap(UUID.init(uuidString:)) ?? UUID()
            UserDefaults.standard.set(deviceID.uuidString, forKey: key)
            cloud = DriveSyncLibrary(containerID: driveContainerID, deviceID: deviceID, metadata: DriveSyncMetadata())
        } else {
            cloud = CloudLibrary(containerID: containerID)
        }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: indexURL.path) {
                state = try JSONDecoder().decode(State.self, from: Data(contentsOf: indexURL))
            }
            try loadCollections()
            clearRemovedFiles(removedBookIDs)
            localBookIDs = Set(state.books.filter { hasLocalCopy(of: $0) }.map(\.id))
            if driveContainerID != nil, state.didQueueDriveMigration != true {
                let localBooks = state.books.filter { FileManager.default.fileExists(atPath: fileURL(for: $0).path) }
                let localIDs = Set(localBooks.map(\.id))
                state.pendingBooks.formUnion(localIDs)
                state.pendingProgress.formUnion(localBooks.filter { $0.progress != nil }.map(\.id))
                let bookmarkIDs = (state.bookmarks ?? [:]).values.filter { localIDs.contains($0.bookID) }.map(\.id)
                state.pendingBookmarks = (state.pendingBookmarks ?? []).union(bookmarkIDs)
                state.didQueueDriveMigration = true
                try persist()
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private var indexURL: URL { directory.appending(path: "Library.json") }

    private func fileURL(for book: Book) -> URL {
        directory.appending(path: book.contentFilename)
    }

    func hasLocalCopy(of book: Book) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(for: book).path)
    }

    func availability(of book: Book) -> BookAvailability {
        if localBookIDs.contains(book.id) { return .downloaded }
        if activeBookDownloads[book.id] != nil { return .downloading }
        return hasSync ? .cloud : .missing
    }

    private func persist() throws {
        try JSONEncoder().encode(state).write(to: indexURL, options: .atomic)
    }

    private func loadCollections() throws {
        if let changes = state.shelfChanges {
            collections = changes.collections
            return
        }

        // In a legacy conflict, keep the assignments imported from NeatReader on Mac.
        #if os(macOS)
        let key = "MacShelfCollections"
        let date = Date.distantPast.addingTimeInterval(1)
        #else
        let key = "MobileShelfCollections"
        let date = Date.distantPast
        #endif
        var changes = ShelfCollectionChanges()
        if let data = UserDefaults.standard.data(forKey: key), !data.isEmpty {
            let legacy = try JSONDecoder().decode(ShelfCollections.self, from: data)
            changes.migrate(legacy, editedAt: date)
        }
        try storeShelf(changes, pending: !changes.isEmpty)
    }

    func updateCollections(_ edit: (inout ShelfCollections) -> Void) {
        let original = state.shelfChanges ?? ShelfCollectionChanges()
        var changes = original
        changes.edit(edit)
        guard changes != original else { return }
        do {
            try storeShelf(changes, pending: true)
            scheduleUpload()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func storeShelf(_ changes: ShelfCollectionChanges, pending: Bool) throws {
        let previousChanges = state.shelfChanges
        let previousPending = state.shelfUploadPending
        state.shelfChanges = changes
        state.shelfUploadPending = pending
        do {
            try persist()
        } catch {
            state.shelfChanges = previousChanges
            state.shelfUploadPending = previousPending
            throw error
        }
        if changes != previousChanges {
            collections = changes.collections
            clearRemovedFiles(changes.removedBookIDs.subtracting(previousChanges?.removedBookIDs ?? []))
        }
    }

    func removeBook(_ book: Book) {
        var changes = state.shelfChanges ?? ShelfCollectionChanges()
        changes.setRemoved(true, for: book.id)
        do {
            try storeShelf(changes, pending: true)
            scheduleUpload()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func renameBook(_ book: Book, to title: String) throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !removedBookIDs.contains(book.id),
              let original = state.books.first(where: { $0.id == book.id }) else { throw ReaderError.removedBook }
        guard !title.isEmpty, title != displayedBook(original).title else { return }
        var changes = state.shelfChanges ?? ShelfCollectionChanges()
        changes.setTitle(title, for: book.id)
        try storeShelf(changes, pending: true)
        scheduleUpload()
    }

    private func clearRemovedFiles(_ ids: Set<Book.ID>) {
        guard !ids.isEmpty else { return }
        localBookIDs.subtract(ids)
        recentDocuments.removeAll { ids.contains($0.id) }
        for book in state.books where ids.contains(book.id) && hasLocalCopy(of: book) {
            do { try FileManager.default.removeItem(at: fileURL(for: book)) }
            catch { self.error = error.localizedDescription }
        }
        #if os(iOS)
        Task(priority: .utility) { await BookReadingCache.shared.remove(ids) }
        #endif
    }

    func importFile(_ url: URL) async throws -> Book {
        let staging = directory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: staging) }
        let book = try await Task.detached(priority: .userInitiated) {
            try BookFile.store(url, in: staging)
        }.value
        let file = fileURL(for: book)
        if !hasLocalCopy(of: book) {
            try FileManager.default.moveItem(at: staging.appending(path: book.contentFilename), to: file)
        }
        localBookIDs.insert(book.id)
        let previousState = state
        let existing = state.books.first(where: { $0.id == book.id })
        let restore = removedBookIDs.contains(book.id)
        if let existing, !restore { return displayedBook(existing) }
        if existing == nil { state.books.append(book) }
        state.pendingBooks.insert(book.id)
        do {
            if restore {
                var changes = state.shelfChanges ?? ShelfCollectionChanges()
                changes.setRemoved(false, for: book.id)
                try storeShelf(changes, pending: true)
            } else {
                try persist()
            }
        } catch {
            state = previousState
            throw error
        }
        scheduleUpload()
        return displayedBook(existing ?? book)
    }

    func openDocument(_ book: Book, downloadProgress: BookDownloadObserver? = nil) async throws -> (Book, TextDocument) {
        guard !removedBookIDs.contains(book.id) else { throw ReaderError.removedBook }
        let current = currentBook(book)
        if let cachedIndex = recentDocuments.firstIndex(where: { $0.id == current.id && $0.title == current.title }) {
            let cached = recentDocuments.remove(at: cachedIndex)
            recentDocuments.insert(cached, at: 0)
            return (current, cached.document)
        }
        let file = try await localFile(for: book, downloadProgress: downloadProgress)
        let book = currentBook(book)
        let load = Task.detached(priority: .userInitiated) {
            #if os(iOS)
            let source = BookReadingCache.Source(file)
            if let source, let document = BookReadingCache.read(book, file: file, source: source) {
                return document
            }
            #endif
            let document = try BookFile.textDocument(at: file, for: book)
            #if os(iOS)
            try Task.checkCancellation()
            if let source {
                Task.detached(priority: .utility) {
                    await BookReadingCache.shared.save(document, for: book, file: file, source: source)
                }
            }
            #endif
            return document
        }
        let document = try await withTaskCancellationHandler { try await load.value } onCancel: { load.cancel() }
        try Task.checkCancellation()
        guard !removedBookIDs.contains(book.id) else { throw ReaderError.removedBook }
        recordTextLength(document.length, for: book.id)
        remember(document, for: book)
        return (currentBook(book), document)
    }

    private func remember(_ document: TextDocument, for book: Book) {
        #if os(iOS)
        recentDocuments.removeAll { $0.id == book.id }
        recentDocuments.insert((book.id, book.title, document), at: 0)
        // Retain several recent books without letting a large library consume unbounded memory.
        while recentDocuments.count > 4 || (recentDocuments.count > 1 &&
            recentDocuments.reduce(0, { $0 + $1.document.length }) > 16_000_000) {
            recentDocuments.removeLast()
        }
        #else
        recentDocuments = [(book.id, book.title, document)]
        #endif
    }

    #if os(iOS)
    func discardReadingMemoryCache() {
        recentDocuments.removeAll()
    }
    #endif

    func checkICloudDrive() async {
        guard let driveContainerID else { return }
        do {
            _ = try await Task.detached(priority: .userInitiated) {
                try ICloudDrive.containerURL(for: driveContainerID)
            }.value
            driveNotice = DriveNotice(title: "iCloud Drive 已连接", message: "导出的书籍可在 iCloud Drive 的 AnyRead 文件夹中查看。")
        } catch {
            self.error = error.localizedDescription
        }
    }

    func exportToICloudDrive(_ book: Book) async {
        guard let driveContainerID else { return }
        do {
            let file = try await localFile(for: book)
            let title = currentBook(book).title
            let name = try await Task.detached(priority: .userInitiated) {
                try ICloudDrive.export(file: file, title: title, format: book.format, containerID: driveContainerID)
            }.value
            driveNotice = DriveNotice(title: "已导出到 iCloud Drive", message: "AnyRead / \(name)")
        } catch {
            self.error = error.localizedDescription
        }
    }

    func localFile(for book: Book, downloadProgress: BookDownloadObserver? = nil) async throws -> URL {
        guard !removedBookIDs.contains(book.id) else { throw ReaderError.removedBook }
        let file = fileURL(for: book)
        if !FileManager.default.fileExists(atPath: file.path) {
            localBookIDs.remove(book.id)
            guard let cloud else { throw ReaderError.missingContent }
            activeBookDownloads[book.id, default: 0] += 1
            defer {
                let remaining = activeBookDownloads[book.id, default: 1] - 1
                activeBookDownloads[book.id] = remaining > 0 ? remaining : nil
            }
            try await cloud.prepare()
            try Task.checkCancellation()
            let data = try await cloud.download(book, progress: downloadProgress)
            try Task.checkCancellation()
            let staging = directory.appending(path: "\(UUID().uuidString).download")
            defer { try? FileManager.default.removeItem(at: staging) }
            try await Task.detached(priority: .userInitiated) {
                guard Book.contentID(for: data, format: book.format) == book.id else { throw ReaderError.missingContent }
                try data.write(to: staging, options: .atomic)
            }.value
            try Task.checkCancellation()
            guard !removedBookIDs.contains(book.id) else { throw ReaderError.removedBook }
            if !hasLocalCopy(of: book) {
                try FileManager.default.moveItem(at: staging, to: file)
            }
        }
        localBookIDs.insert(book.id)
        return file
    }

    func loadMissingTextLengths() async {
        let candidates = state.books.filter { $0.progress != nil && $0.textLength == nil && $0.format != .pdf }
        for book in candidates {
            guard !Task.isCancelled else { return }
            let file = fileURL(for: book)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            let measure = Task.detached(priority: .utility) {
                try? BookFile.textLength(at: file, for: book)
            }
            let length = await withTaskCancellationHandler { await measure.value } onCancel: { measure.cancel() }
            guard !Task.isCancelled else { return }
            if let length { recordTextLength(length, for: book.id) }
        }
    }

    func recordTextLength(_ length: Int, for id: String) {
        if let index = state.books.firstIndex(where: { $0.id == id }), state.books[index].textLength == nil {
            state.books[index].textLength = length
            do { try persist() } catch { self.error = error.localizedDescription }
        }
    }

    func savePosition(_ offset: Int, for id: String) {
        guard let index = state.books.firstIndex(where: { $0.id == id }),
              state.books[index].progress?.offset != offset else { return }
        state.books[index].progress = ReadingProgress(offset: offset, updatedAt: Date())
        state.pendingProgress.insert(id)
        progressUploadErrors[id] = nil
        do {
            try persist()
        } catch {
            self.error = error.localizedDescription
        }
        scheduleUpload()
    }

    func readingSyncStatus(for book: Book) -> (text: String, icon: String) {
        if cloud == nil { return ("仅本机保存", "icloud.slash") }
        let transfer = state.progressTransfers?[book.id]
        let pending = state.pendingProgress.contains(book.id)
        if progressUploadErrors[book.id] != nil || (syncError != nil && (pending || transfer == .awaitingUpload)) {
            return ("同步失败 · 点击重试", "exclamationmark.icloud")
        }
        if pending { return ("进度待上传", "icloud.and.arrow.up") }
        switch transfer {
        case .awaitingUpload: return ("等待 iCloud 上传", "icloud.and.arrow.up")
        case .uploaded(let date): return ("已上传 \(Self.syncTime(date))", "checkmark.icloud")
        case .received(let date): return ("已接收 \(Self.syncTime(date))", "icloud.and.arrow.down")
        case nil:
            return (book.progress == nil ? "iCloud 进度同步" : "进度已保存", "icloud")
        }
    }

    private static func syncTime(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return date.formatted(.dateTime.hour().minute().second())
        }
        return date.formatted(.dateTime.month().day().hour().minute())
    }

    func readerMarks(for bookID: Book.ID) -> [ReaderMark] {
        state.readerMarks?[bookID] ?? []
    }

    func setReaderMark(_ mark: ReaderMark, for bookID: Book.ID, removing: Bool = false) {
        guard !removedBookIDs.contains(bookID) else { return }
        let previous = state.readerMarks
        var marks = readerMarks(for: bookID)
        marks.removeAll { $0.id == mark.id }
        if !removing { marks.append(mark) }
        marks.sort { $0.offset < $1.offset }
        state.readerMarks = previous ?? [:]
        state.readerMarks?[bookID] = marks.isEmpty ? nil : marks
        do {
            try persist()
        } catch {
            state.readerMarks = previous
            self.error = error.localizedDescription
        }
    }

    func bookmarks(for bookID: String) -> [Bookmark] {
        (state.bookmarks ?? [:]).values
            .filter { $0.bookID == bookID && !$0.isDeleted }
            .sorted { $0.offset < $1.offset }
    }

    func setBookmark(for bookID: String, offset: Int, excerpt: String, isDeleted: Bool) {
        let bookmark = Bookmark(bookID: bookID, offset: offset, excerpt: excerpt, updatedAt: Date(),
                                isDeleted: isDeleted)
        if state.bookmarks?[bookmark.id]?.isDeleted == isDeleted { return }
        state.bookmarks = state.bookmarks ?? [:]
        state.bookmarks?[bookmark.id] = bookmark
        state.pendingBookmarks = state.pendingBookmarks ?? []
        state.pendingBookmarks?.insert(bookmark.id)
        do {
            try persist()
        } catch {
            self.error = error.localizedDescription
        }
        scheduleUpload()
    }

    private func scheduleUpload() {
        uploadTask?.cancel()
        uploadTask = Task {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            await synchronize()
        }
    }

    func syncFromInterface() async {
        if let refreshTask { await refreshTask.value }
        await synchronize()
        if let failure = syncError ?? progressUploadErrors.values.first { error = failure }
    }

    func synchronize() async {
        guard let cloud else { return }
        if let refreshTask {
            await refreshTask.value
            return
        }
        let task = Task { await sync(with: cloud) }
        refreshTask = task
        await task.value
        refreshTask = nil
    }

    private func sync(with cloud: any LibrarySyncStore) async {
        do {
            try await cloud.prepare()
            var shelfError: String?
            if let drive = cloud as? DriveSyncLibrary {
                do { try await syncShelf(in: drive) }
                catch { shelfError = error.localizedDescription }
            }
            for id in state.pendingBooks {
                guard !removedBookIDs.contains(id),
                      let book = state.books.first(where: { $0.id == id }) else { continue }
                try await cloud.upload(book, file: fileURL(for: book))
                state.pendingBooks.remove(id)
                try persist()
            }
            for id in state.pendingProgress {
                guard !removedBookIDs.contains(id), !state.pendingBooks.contains(id),
                      let progress = state.books.first(where: { $0.id == id })?.progress else { continue }
                let saved = try await cloud.save(progress, for: id)
                if let index = state.books.firstIndex(where: { $0.id == id }),
                   state.books[index].progress == progress {
                    state.books[index].progress = saved
                    state.pendingProgress.remove(id)
                    let transfer: ProgressTransfer
                    if cloud is DriveSyncLibrary {
                        transfer = .awaitingUpload
                    } else {
                        transfer = saved == progress ? .uploaded(Date()) : .received(Date())
                    }
                    state.setProgressTransfer(transfer, for: id)
                    try persist()
                }
            }
            for id in state.pendingBookmarks ?? [] {
                guard let bookmark = state.bookmarks?[id], !removedBookIDs.contains(bookmark.bookID),
                      !state.pendingBooks.contains(bookmark.bookID) else { continue }
                let saved = try await cloud.save(bookmark)
                if state.bookmarks?[id] == bookmark {
                    state.bookmarks?[id] = saved
                    state.pendingBookmarks?.remove(id)
                    try persist()
                }
            }
            let catalog = try await cloud.catalog()
            for remote in catalog.books {
                if let index = state.books.firstIndex(where: { $0.id == remote.id }) {
                    if state.books[index].textLength == nil {
                        state.books[index].textLength = remote.textLength
                    }
                    if state.books[index].fileSize == nil {
                        state.books[index].fileSize = remote.fileSize
                    }
                    if let progress = remote.progress,
                       progress.updatedAt > (state.books[index].progress?.updatedAt ?? .distantPast) {
                        state.books[index].progress = progress
                        state.pendingProgress.remove(remote.id)
                        state.setProgressTransfer(.received(Date()), for: remote.id)
                        progressUploadErrors[remote.id] = nil
                    }
                } else {
                    state.books.append(remote)
                    if !removedBookIDs.contains(remote.id), hasLocalCopy(of: remote) {
                        localBookIDs.insert(remote.id)
                    }
                    if remote.progress != nil { state.setProgressTransfer(.received(Date()), for: remote.id) }
                }
            }
            for bookmark in catalog.bookmarks {
                if bookmark.updatedAt > (state.bookmarks?[bookmark.id]?.updatedAt ?? .distantPast) {
                    state.bookmarks = state.bookmarks ?? [:]
                    state.bookmarks?[bookmark.id] = bookmark
                    state.pendingBookmarks?.remove(bookmark.id)
                }
            }
            if let drive = cloud as? DriveSyncLibrary { await checkProgressUploads(in: drive) }
            try persist()
            syncError = shelfError
            lastSyncCheck = Date()
        } catch {
            syncError = error.localizedDescription
        }
    }

    private func syncShelf(in drive: DriveSyncLibrary) async throws {
        if state.shelfUploadPending == true, let submitted = state.shelfChanges {
            try await drive.saveShelf(submitted)
            if state.shelfChanges == submitted {
                try storeShelf(submitted, pending: false)
            }
        }

        let remoteChanges = try await drive.shelfChanges()
        let original = state.shelfChanges ?? ShelfCollectionChanges()
        var merged = original
        for changes in remoteChanges { merged.merge(changes) }
        if merged != original {
            try storeShelf(merged, pending: state.shelfUploadPending == true)
        }
    }

    private func checkProgressUploads(in drive: DriveSyncLibrary) async {
        for (id, transfer) in state.progressTransfers ?? [:]
            where transfer == .awaitingUpload && !removedBookIDs.contains(id) {
            let result: Result<Bool, Error>
            do { result = .success(try await drive.isProgressUploaded(for: id)) }
            catch { result = .failure(error) }
            guard !state.pendingProgress.contains(id), state.progressTransfers?[id] == .awaitingUpload else { continue }
            switch result {
            case .success(let uploaded):
                progressUploadErrors[id] = nil
                if uploaded { state.setProgressTransfer(.uploaded(Date()), for: id) }
            case .failure(let error):
                progressUploadErrors[id] = error.localizedDescription
            }
        }
    }

    private(set) var syncError: String?
}

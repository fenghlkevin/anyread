import Foundation

actor DriveSyncLibrary: LibrarySyncStore {
    private struct PositionRecord: Codable {
        let bookID: String
        let progress: ReadingProgress
    }

    private let containerID: String
    private let deviceID: UUID
    private let metadata: DriveSyncMetadata
    private var directory: URL?
    private var activeDownloads: [Book.ID: Int] = [:]

    init(containerID: String, deviceID: UUID, metadata: DriveSyncMetadata) {
        self.containerID = containerID
        self.deviceID = deviceID
        self.metadata = metadata
    }

    func prepare() throws {
        guard directory == nil else { return }
        // Outside Documents so sync metadata stays separate from user-facing exports.
        let root = try ICloudDrive.containerURL(for: containerID)
            .appending(path: "LibrarySync-v1", directoryHint: .isDirectory)
        for name in ["Books", "Progress", "Bookmarks", "Shelf"] {
            try FileManager.default.createDirectory(at: root.appending(path: name, directoryHint: .isDirectory),
                                                    withIntermediateDirectories: true)
        }
        directory = root
    }

    func upload(_ book: Book, file: URL) throws {
        let folder = try folder("Books")
        let content = folder.appending(path: book.contentFilename)
        let manifest = folder.appending(path: book.id + ".json")
        if !exists(content) {
            let manager = FileManager.default
            let staging = manager.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try manager.createDirectory(at: staging, withIntermediateDirectories: false)
            defer { try? manager.removeItem(at: staging) }
            let staged = staging.appending(path: book.contentFilename)
            try manager.copyItem(at: file, to: staged)
            do {
                try manager.setUbiquitous(true, itemAt: staged, destinationURL: content)
            } catch let error as CocoaError where error.code == .fileWriteFileExists && exists(content) {
                // Both devices can independently import the same content hash.
            }
        }
        if !exists(manifest) {
            var metadata = book
            metadata.progress = nil
            try write(metadata, at: manifest)
        }
    }

    func download(_ book: Book, progress: BookDownloadObserver?) async throws -> Data {
        let file = try folder("Books").appending(path: book.contentFilename)
        activeDownloads[book.id, default: 0] += 1
        var transferURL = file
        defer {
            let remaining = activeDownloads[book.id, default: 1] - 1
            activeDownloads[book.id] = remaining > 0 ? remaining : nil
            if remaining == 0, Task.isCancelled {
                var item = transferURL
                item.removeAllCachedResourceValues()
                let status = try? item.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
                if status?.ubiquitousItemDownloadingStatus == .notDownloaded {
                    try? FileManager.default.evictUbiquitousItem(at: item)
                }
            }
        }
        var meter = BookDownloadMeter()
        var previous: BookDownloadProgress?
        var highestFraction = 0.0
        var downloadStarted = false
        // The book card can arrive before iCloud has finished transferring the file.
        var deadline = ContinuousClock.now + .seconds(90)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let item = await metadata.downloadItem(for: file)
            transferURL = item?.url ?? file
            if let data = try downloadedData(at: transferURL, discovered: item != nil) {
                await progress?(meter.update(fraction: 1, totalBytes: Int64(data.count), isComplete: true))
                return data
            }
            let update = meter.update(fraction: item?.fraction, totalBytes: book.fileSize ?? item?.bytes)
            let fraction = update.fraction ?? 0
            let isDownloading = item?.isDownloading == true
            if (isDownloading && !downloadStarted) || fraction > highestFraction {
                deadline = ContinuousClock.now + .seconds(90)
            }
            downloadStarted = downloadStarted || isDownloading
            highestFraction = max(highestFraction, fraction)
            if update != previous {
                previous = update
                await progress?(update)
            }
            try await Task.sleep(for: .milliseconds(350))
        }
        throw ReaderError.downloadPending
    }

    func save(_ progress: ReadingProgress, for bookID: String) throws -> ReadingProgress {
        let record = PositionRecord(bookID: bookID, progress: progress)
        try write(record, at: progressFile(for: bookID))
        return progress
    }

    func isProgressUploaded(for bookID: Book.ID) throws -> Bool {
        let file = try progressFile(for: bookID)
        let values = try file.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey,
                                                         .ubiquitousItemIsUploadingKey,
                                                         .ubiquitousItemUploadingErrorKey])
        if let error = values.ubiquitousItemUploadingError { throw error }
        return values.ubiquitousItemIsUploaded == true && values.ubiquitousItemIsUploading != true
    }

    func save(_ bookmark: Bookmark) throws -> Bookmark {
        let file = try folder("Bookmarks").appending(path: "\(bookmark.id)-\(deviceID.uuidString).json")
        try write(bookmark, at: file)
        return bookmark
    }

    func saveShelf(_ changes: ShelfCollectionChanges) throws {
        let file = try folder("Shelf").appending(path: deviceID.uuidString + ".json")
        try write(changes, at: file)
    }

    func shelfChanges() async throws -> [ShelfCollectionChanges] {
        let discovered = await metadata.fileURLs()
        return try records(ShelfCollectionChanges.self, in: "Shelf", discovered: discovered).map(\.1)
    }

    func catalog() async throws -> (books: [Book], bookmarks: [Bookmark]) {
        let discovered = await metadata.fileURLs()
        var positions: [Book.ID: ReadingProgress] = [:]
        for (file, record) in try records(PositionRecord.self, in: "Progress", discovered: discovered) {
            guard Self.isBookID(record.bookID), record.progress.offset >= 0,
                  file.lastPathComponent.hasPrefix(record.bookID + "-") else { continue }
            if record.progress.updatedAt > (positions[record.bookID]?.updatedAt ?? .distantPast) {
                positions[record.bookID] = record.progress
            }
        }

        var bookmarks: [String: Bookmark] = [:]
        for (file, bookmark) in try records(Bookmark.self, in: "Bookmarks", discovered: discovered) {
            guard Self.isBookID(bookmark.bookID), bookmark.offset >= 0,
                  file.lastPathComponent.hasPrefix(bookmark.id + "-") else { continue }
            if bookmark.updatedAt > (bookmarks[bookmark.id]?.updatedAt ?? .distantPast) {
                bookmarks[bookmark.id] = bookmark
            }
        }

        let books = try records(Book.self, in: "Books", discovered: discovered).compactMap { file, book -> Book? in
            guard Self.isBookID(book.id), file.deletingPathExtension().lastPathComponent == book.id else { return nil }
            var book = book
            book.progress = positions[book.id]
            return book
        }
        return (books, Array(bookmarks.values))
    }

    private func folder(_ name: String) throws -> URL {
        guard let directory else { throw ICloudDriveError.unavailable }
        return directory.appending(path: name, directoryHint: .isDirectory)
    }

    private func progressFile(for bookID: Book.ID) throws -> URL {
        try folder("Progress").appending(path: "\(bookID)-\(deviceID.uuidString).json")
    }

    private func records<T: Decodable>(_ type: T.Type, in folderName: String,
                                       discovered: Set<URL>) throws -> [(URL, T)] {
        let folder = try folder(folderName)
        let path = folder.resolvingSymlinksInPath().path
        let remoteNames = Set(discovered.filter {
            $0.deletingLastPathComponent().resolvingSymlinksInPath().path == path
        }.map { $0.lastPathComponent })
        let items = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let names = Set(items.map { materializedURL($0).lastPathComponent }).union(remoteNames)
        return try names.sorted().compactMap { name in
            let file = folder.appending(path: name)
            guard file.pathExtension == "json",
                  let data = try downloadedData(at: file, discovered: remoteNames.contains(name)),
                  let record = try? JSONDecoder().decode(type, from: data) else { return nil }
            return (file, record)
        }
    }

    private func materializedURL(_ url: URL) -> URL {
        let name = url.lastPathComponent
        guard name.hasPrefix("."), name.hasSuffix(".icloud") else { return url }
        return url.deletingLastPathComponent().appending(path: String(name.dropFirst().dropLast(".icloud".count)))
    }

    private func exists(_ url: URL) -> Bool {
        let placeholder = url.deletingLastPathComponent().appending(path: "." + url.lastPathComponent + ".icloud")
        let manager = FileManager.default
        return manager.fileExists(atPath: url.path) || manager.fileExists(atPath: placeholder.path)
    }

    private func downloadedData(at url: URL, discovered: Bool) throws -> Data? {
        guard discovered || exists(url) else { return nil }
        var url = url
        // A query can yield the same URL on successive polls while its placeholder is changing.
        url.removeAllCachedResourceValues()
        let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey,
                                                        .ubiquitousItemIsDownloadingKey])
        if values?.ubiquitousItemDownloadingStatus == .notDownloaded
            || !FileManager.default.fileExists(atPath: url.path) {
            guard values?.ubiquitousItemIsDownloading != true else { return nil }
            do { try FileManager.default.startDownloadingUbiquitousItem(at: url) }
            catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                // The metadata can arrive before a local placeholder is visible.
            }
            return nil
        }

        var coordinationError: NSError?
        var result: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { file in
            result = Result { try Data(contentsOf: file) }
        }
        if let coordinationError { throw coordinationError }
        return try result?.get()
    }

    private func write<T: Encodable>(_ record: T, at url: URL) throws {
        let data = try JSONEncoder().encode(record)
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { file in
            result = Result { try data.write(to: file, options: .atomic) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw ICloudDriveError.unavailable }
        try result.get()
    }

    private static func isBookID(_ id: String) -> Bool {
        id.utf8.count == 64 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

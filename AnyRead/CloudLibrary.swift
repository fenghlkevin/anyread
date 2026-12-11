import CloudKit
import Foundation

actor CloudLibrary: LibrarySyncStore {
    private let database: CKDatabase
    private let zone = CKRecordZone.ID(zoneName: "AnyReadLibrary")
    private var ready = false

    init?(containerID: String?) {
        guard let containerID else { return nil }
        database = CKContainer(identifier: containerID).privateCloudDatabase
    }

    func prepare() async throws {
        guard !ready else { return }
        let zones = try await database.allRecordZones()
        if !zones.contains(where: { $0.zoneID == zone }) {
            _ = try await database.save(CKRecordZone(zoneID: zone))
        }
        ready = true
    }

    func catalog() async throws -> (books: [Book], bookmarks: [Bookmark]) {
        var books: [String: Book] = [:]
        var bookmarks: [String: Bookmark] = [:]
        var progress: [String: ReadingProgress] = [:]
        var token: CKServerChangeToken?
        var more = true
        while more {
            let page = try await database.recordZoneChanges(
                inZoneWith: zone, since: token,
                desiredKeys: ["title", "addedAt", "textLength", "fileFormat", "offset", "updatedAt", "bookID", "excerpt", "isDeleted"]
            )
            for (id, result) in page.modificationResultsByID {
                let record = try result.get().record
                switch record.recordType {
                case "Book":
                    if let title = record["title"] as? String, let addedAt = record["addedAt"] as? Date {
                        books[id.recordName] = Book(id: id.recordName, title: title, addedAt: addedAt,
                                                    textLength: record["textLength"] as? Int,
                                                    fileFormat: (record["fileFormat"] as? String).flatMap(BookFormat.init(rawValue:)))
                    }
                case "ReadingProgress":
                    progress[String(id.recordName.dropFirst("progress-".count))] = Self.progress(from: record)
                case "Bookmark":
                    bookmarks[id.recordName] = Self.bookmark(from: record)
                default:
                    break
                }
            }
            for deletion in page.deletions {
                if deletion.recordType == "Book" {
                    books.removeValue(forKey: deletion.recordID.recordName)
                } else if deletion.recordType == "Bookmark" {
                    bookmarks.removeValue(forKey: deletion.recordID.recordName)
                } else if deletion.recordType == "ReadingProgress" {
                    progress.removeValue(forKey: String(deletion.recordID.recordName.dropFirst("progress-".count)))
                }
            }
            token = page.changeToken
            more = page.moreComing
        }
        let catalogBooks = books.values.map { book in
            var result = book
            result.progress = progress[book.id]
            return result
        }
        return (catalogBooks, Array(bookmarks.values))
    }

    func upload(_ book: Book, file: URL) async throws {
        let record = CKRecord(recordType: "Book", recordID: CKRecord.ID(recordName: book.id, zoneID: zone))
        record["title"] = book.title
        record["addedAt"] = book.addedAt
        if let length = book.textLength { record["textLength"] = length }
        if book.format != .txt { record["fileFormat"] = book.format.rawValue }
        record["content"] = CKAsset(fileURL: file)
        do {
            _ = try await database.save(record)
        } catch let error as CKError where error.code == .serverRecordChanged {
            // The same file can be independently imported on both devices.
        }
    }

    private enum DownloadEvent: Sendable {
        case progress(Double), content(Data)
    }

    func download(_ book: Book, progress: BookDownloadObserver?) async throws -> Data {
        let id = CKRecord.ID(recordName: book.id, zoneID: zone)
        let operation = CKFetchRecordsOperation(recordIDs: [id])
        operation.desiredKeys = ["content"]
        let events = AsyncThrowingStream<DownloadEvent, Error> { continuation in
            operation.perRecordProgressBlock = { _, fraction in
                continuation.yield(.progress(fraction))
            }
            operation.perRecordResultBlock = { _, result in
                do {
                    let record = try result.get()
                    guard let file = (record["content"] as? CKAsset)?.fileURL else {
                        throw ReaderError.missingContent
                    }
                    continuation.yield(.content(try Data(contentsOf: file)))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            operation.fetchRecordsResultBlock = { result in
                switch result {
                case .success: continuation.finish()
                case .failure(let error): continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { [weak operation] _ in operation?.cancel() }
            database.add(operation)
        }
        var meter = BookDownloadMeter()
        for try await event in events {
            try Task.checkCancellation()
            switch event {
            case .progress(let fraction):
                await progress?(meter.update(fraction: fraction, totalBytes: book.fileSize))
            case .content(let data):
                await progress?(meter.update(fraction: 1, totalBytes: Int64(data.count), isComplete: true))
                return data
            }
        }
        try Task.checkCancellation()
        throw ReaderError.missingContent
    }

    func save(_ progress: ReadingProgress, for bookID: String) async throws -> ReadingProgress {
        let id = CKRecord.ID(recordName: "progress-\(bookID)", zoneID: zone)
        var record: CKRecord
        do {
            record = try await database.record(for: id)
        } catch let error as CKError where error.code == .unknownItem {
            record = CKRecord(recordType: "ReadingProgress", recordID: id)
        }
        for attempt in 0..<3 {
            if let current = Self.progress(from: record), current.updatedAt >= progress.updatedAt {
                return current
            }
            record["offset"] = progress.offset
            record["updatedAt"] = progress.updatedAt
            do {
                _ = try await database.save(record)
                return progress
            } catch let error as CKError where error.code == .serverRecordChanged && attempt < 2 {
                record = try await database.record(for: id)
            }
        }
        return progress
    }

    func save(_ bookmark: Bookmark) async throws -> Bookmark {
        let id = CKRecord.ID(recordName: bookmark.id, zoneID: zone)
        for attempt in 0..<3 {
            let record: CKRecord
            do {
                record = try await database.record(for: id)
            } catch let error as CKError where error.code == .unknownItem {
                record = CKRecord(recordType: "Bookmark", recordID: id)
            }
            if let current = Self.bookmark(from: record), current.updatedAt >= bookmark.updatedAt {
                return current
            }
            record["bookID"] = bookmark.bookID
            record["offset"] = bookmark.offset
            record["excerpt"] = bookmark.excerpt
            record["updatedAt"] = bookmark.updatedAt
            record["isDeleted"] = bookmark.isDeleted ? 1 : 0
            do {
                _ = try await database.save(record)
                return bookmark
            } catch let error as CKError where error.code == .serverRecordChanged && attempt < 2 {
                continue
            }
        }
        preconditionFailure("The final attempt returns or throws.")
    }

    private static func bookmark(from record: CKRecord) -> Bookmark? {
        guard let bookID = record["bookID"] as? String,
              let offset = record["offset"] as? Int,
              let excerpt = record["excerpt"] as? String,
              let updatedAt = record["updatedAt"] as? Date,
              let deleted = record["isDeleted"] as? Int else { return nil }
        return Bookmark(bookID: bookID, offset: offset, excerpt: excerpt, updatedAt: updatedAt,
                        isDeleted: deleted != 0)
    }

    private static func progress(from record: CKRecord) -> ReadingProgress? {
        guard let offset = record["offset"] as? Int,
              let updatedAt = record["updatedAt"] as? Date else { return nil }
        return ReadingProgress(offset: offset, updatedAt: updatedAt)
    }
}

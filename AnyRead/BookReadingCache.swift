#if os(iOS)
import Foundation

actor BookReadingCache {
    static let shared = BookReadingCache()

    struct Source: Codable, Equatable, Sendable {
        let size: Int
        let modifiedAt: Date

        init?(_ file: URL) {
            var file = file
            file.removeAllCachedResourceValues()
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = values.fileSize, let modifiedAt = values.contentModificationDate else { return nil }
            self.size = size
            self.modifiedAt = modifiedAt
        }
    }

    private struct Snapshot: Codable {
        let source: Source
        let title: String
        let text: String
        let chapters: [TextChapter]
        let illustrations: [Int: EPUBIllustration]
    }

    private static var directory: URL {
        URL.cachesDirectory.appending(path: "ReadingText-v1", directoryHint: .isDirectory)
    }

    private static let maximumEntrySize = 32 * 1024 * 1024
    private static let maximumCacheSize = 128 * 1024 * 1024

    nonisolated static func read(_ book: Book, file: URL, source: Source) -> TextDocument? {
        guard let entry = entryURL(for: book.id),
              let size = try? entry.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maximumEntrySize,
              let data = try? Data(contentsOf: entry, options: .mappedIfSafe),
              let snapshot = try? PropertyListDecoder().decode(Snapshot.self, from: data),
              snapshot.source == source, snapshot.title == book.title,
              !snapshot.text.isEmpty, snapshot.chapters.first?.id == 0 else { return nil }

        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: entry.path)
        return TextDocument(text: snapshot.text, title: book.title, suppliedChapters: snapshot.chapters,
                            illustrations: snapshot.illustrations,
                            illustrationArchive: book.format == .epub ? file : nil)
    }

    func save(_ document: TextDocument, for book: Book, file: URL, source: Source) {
        guard let entry = Self.entryURL(for: book.id), document.text.utf8.count <= Self.maximumEntrySize else { return }
        let snapshot = Snapshot(source: source, title: book.title, text: document.text,
                                chapters: document.chapters, illustrations: document.illustrations)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(snapshot), data.count <= Self.maximumEntrySize,
              Source(file) == source else { return }
        do {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            try data.write(to: entry, options: .atomic)
            trim()
        } catch {
            // The original file is always used when the derived cache is unavailable.
        }
    }

    func remove(_ ids: Set<Book.ID>) {
        for id in ids {
            if let entry = Self.entryURL(for: id) { try? FileManager.default.removeItem(at: entry) }
        }
    }

    private static func entryURL(for id: Book.ID) -> URL? {
        guard id.utf8.count == 64, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { return nil }
        return directory.appending(path: id + ".plist")
    }

    private func trim() {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: Self.directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
        ) else { return }
        let entries = items.compactMap { item -> (url: URL, size: Int, date: Date)? in
            guard item.pathExtension == "plist", let values = try? item.resourceValues(forKeys: keys),
                  let size = values.fileSize else { return nil }
            return (item, size, values.contentModificationDate ?? .distantPast)
        }.sorted { $0.date < $1.date }

        var size = entries.reduce(0) { $0 + $1.size }
        for entry in entries where size > Self.maximumCacheSize {
            if (try? FileManager.default.removeItem(at: entry.url)) != nil { size -= entry.size }
        }
    }
}
#endif

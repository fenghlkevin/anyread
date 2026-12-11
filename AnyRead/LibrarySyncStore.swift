import Foundation

protocol LibrarySyncStore: Actor {
    func prepare() async throws
    func catalog() async throws -> (books: [Book], bookmarks: [Bookmark])
    func upload(_ book: Book, file: URL) async throws
    func download(_ book: Book, progress: BookDownloadObserver?) async throws -> Data
    func save(_ progress: ReadingProgress, for bookID: String) async throws -> ReadingProgress
    func save(_ bookmark: Bookmark) async throws -> Bookmark
}

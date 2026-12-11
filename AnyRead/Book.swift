import CryptoKit
import Foundation
import UniformTypeIdentifiers

enum BookFormat: String, Codable, Sendable {
    case txt, epub, pdf, md, rtf

    init?(fileExtension: String) {
        let suffix = fileExtension.lowercased()
        self.init(rawValue: suffix == "markdown" ? "md" : suffix)
    }

    var label: String { rawValue.uppercased() }

    static let importTypes: [UTType] = [
        .plainText, .epub, .pdf, .rtf,
        UTType(filenameExtension: "md"), UTType(filenameExtension: "markdown")
    ].compactMap { $0 }
}

enum BookAvailability {
    case cloud, downloading, downloaded, missing

    var title: String {
        switch self {
        case .cloud: "云端"
        case .downloading: "下载中"
        case .downloaded: "已下载"
        case .missing: "缺少文件"
        }
    }

    var symbol: String {
        switch self {
        case .cloud: "icloud"
        case .downloading: "icloud.and.arrow.down"
        case .downloaded: "checkmark.circle.fill"
        case .missing: "exclamationmark.circle"
        }
    }
}

struct Book: Codable, Identifiable, Sendable {
    let id: String
    var title: String
    let addedAt: Date
    var progress: ReadingProgress?
    var textLength: Int?
    // Books saved before format support are TXT and keep their original IDs and paths.
    var fileFormat: BookFormat?
    var fileSize: Int64?

    var format: BookFormat { fileFormat ?? .txt }
    var contentFilename: String { "\(id).\(format.rawValue)" }

    var fractionRead: Double? {
        guard let progress else { return 0 }
        guard let textLength, textLength > 0 else { return nil }
        return min(1, max(0, Double(progress.offset) / Double(max(1, textLength - 1))))
    }

    static func contentID(for data: Data, format: BookFormat) -> String {
        var digest = SHA256()
        if format != .txt { digest.update(data: Data((format.rawValue + "\0").utf8)) }
        digest.update(data: data)
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

struct ReadingProgress: Codable, Equatable, Sendable {
    let offset: Int
    let updatedAt: Date
}

enum ReaderError: LocalizedError {
    case emptyBook, unsupportedEncoding, missingContent, downloadPending, removedBook
    case unsupportedFormat, invalidEPUB, protectedEPUB, invalidPDF, invalidRTF

    var errorDescription: String? {
        switch self {
        case .emptyBook: "文件中没有可阅读的文字。"
        case .unsupportedEncoding: "无法识别文本编码。请使用 UTF-8、UTF-16 或 GB18030。"
        case .missingContent: "书籍文件还未下载。"
        case .downloadPending: "iCloud 还在传输这本书，请稍后重试。"
        case .removedBook: "这本书已从书架删除。"
        case .unsupportedFormat: "请选择 TXT、EPUB、PDF、Markdown 或 RTF 文件。"
        case .invalidEPUB: "EPUB 文件不完整，或没有可阅读的章节。"
        case .protectedEPUB: "此 EPUB 的正文受到加密保护。"
        case .invalidPDF: "无法打开此 PDF 文件。"
        case .invalidRTF: "无法识别此 RTF 文档。"
        }
    }
}

enum PlainText {
    static func decode(_ data: Data) throws -> String {
        let text: String?
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            text = String(data: data, encoding: .utf16)
        } else {
            let gb18030 = CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
            text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: String.Encoding(rawValue: gb18030))
        }
        guard let text else { throw ReaderError.unsupportedEncoding }
        return try normalized(text)
    }

    static func normalized(_ text: String) throws -> String {
        let whitespace = CharacterSet.whitespacesAndNewlines
        guard !text.unicodeScalars.allSatisfy(whitespace.contains) else {
            throw ReaderError.emptyBook
        }
        guard text.utf8.contains(13) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
            .replacingOccurrences(of: "\r", with: "\n", options: .literal)
    }
}

struct Bookmark: Codable, Identifiable, Equatable, Sendable {
    let bookID: String
    let offset: Int
    let excerpt: String
    let updatedAt: Date
    let isDeleted: Bool

    var id: String { "bookmark-\(bookID)-\(offset)" }
}


enum ReaderMarkColor: String, Codable, Sendable {
    case yellow, green, blue, pink, purple
}

struct ReaderMark: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let offset: Int
    let length: Int
    let color: ReaderMarkColor
    var note: String
}

import CoreGraphics
import Foundation
import UniformTypeIdentifiers

enum BookFile {
    static func store(_ source: URL, in directory: URL) throws -> Book {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let contentType = try? source.resourceValues(forKeys: [.contentTypeKey]).contentType
        guard let format = BookFormat(fileExtension: source.pathExtension)
            ?? (contentType?.conforms(to: .plainText) == true ? .txt : nil) else {
            throw ReaderError.unsupportedFormat
        }
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        let id = Book.contentID(for: data, format: format)
        let fileTitle = source.deletingPathExtension().lastPathComponent
        let title: String
        let length: Int?
        switch format {
        case .epub:
            title = try EPUBFile.title(at: source) ?? fileTitle
            length = nil
        case .pdf:
            guard let pdf = CGPDFDocument(source as CFURL), pdf.numberOfPages > 0 || !pdf.isUnlocked else {
                throw ReaderError.invalidPDF
            }
            title = fileTitle
            length = pdf.isUnlocked ? pdf.numberOfPages : nil
        case .txt, .md, .rtf:
            title = fileTitle
            length = try text(data, format: format).utf16.count
        }
        let book = Book(id: id, title: title, addedAt: Date(), textLength: length,
                        fileFormat: format == .txt ? nil : format, fileSize: Int64(data.count))
        try data.write(to: directory.appendingPathComponent(book.contentFilename), options: .atomic)
        return book
    }

    static func textDocument(at file: URL, for book: Book) throws -> TextDocument {
        if book.format == .epub { return try EPUBFile.document(at: file, title: book.title) }
        let contents = try text(Data(contentsOf: file, options: .mappedIfSafe), format: book.format)
        try Task.checkCancellation()
        return TextDocument(text: contents, title: book.title)
    }

    static func textLength(at file: URL, for book: Book) throws -> Int {
        if book.format == .epub { return try textDocument(at: file, for: book).length }
        return try text(Data(contentsOf: file, options: .mappedIfSafe), format: book.format).utf16.count
    }

    private static func text(_ data: Data, format: BookFormat) throws -> String {
        switch format {
        case .txt:
            return try PlainText.decode(data)
        case .md:
            let source = try PlainText.decode(data)
            let rendered = source.components(separatedBy: "\n").map { line in
                guard !line.hasPrefix("#") else { return line }
                let markedUp = try? AttributedString(markdown: line, options: .init(
                    interpretedSyntax: .inlineOnlyPreservingWhitespace
                ))
                return markedUp.map { String($0.characters) } ?? line
            }
            return rendered.joined(separator: "\n")
        case .rtf:
            guard let richText = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf],
                                                         documentAttributes: nil) else { throw ReaderError.invalidRTF }
            return try PlainText.normalized(richText.string)
        case .epub, .pdf:
            throw ReaderError.unsupportedFormat
        }
    }
}

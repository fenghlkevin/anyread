import Foundation
import ZIPFoundation

struct EPUBIllustration: Codable, Sendable {
    let path: String
    let mimeType: String
    let alt: String
}

enum EPUBFile {
    private struct Item {
        let path: String
        let mediaType: String
    }

    private struct Package {
        let archive: Archive
        let entries: [String: Entry]
        let title: String?
        let spine: [Item]
        let images: [String: String]
        let nav: Item?
        let ncx: Item?
        let protectedPaths: Set<String>

        init(url: URL) throws {
            guard let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil) else {
                throw ReaderError.invalidEPUB
            }
            self.archive = archive
            // Archive[path] walks the ZIP directory. Index it once for large EPUB spines.
            let entries = Dictionary(archive.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            self.entries = entries
            let container = MetadataXML()
            try EPUBFile.parse(entries["META-INF/container.xml"], in: archive, into: container)
            guard let root = container.packagePath.flatMap({ EPUBFile.resolve($0) }) else {
                throw ReaderError.invalidEPUB
            }
            let metadata = MetadataXML(relativeTo: root)
            try EPUBFile.parse(entries[root], in: archive, into: metadata)
            let parts = metadata.spine.compactMap { metadata.manifest[$0] }.filter {
                $0.mediaType == "application/xhtml+xml" || $0.mediaType == "text/html"
            }
            guard !parts.isEmpty else { throw ReaderError.invalidEPUB }
            spine = parts
            title = metadata.title.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let imageTypes: Set<String> = ["image/jpeg", "image/png", "image/gif", "image/webp", "image/avif"]
            images = metadata.manifest.values.reduce(into: [:]) { images, item in
                if imageTypes.contains(item.mediaType) { images[item.path] = item.mediaType }
            }
            nav = metadata.navID.flatMap { metadata.manifest[$0] }
            ncx = metadata.tocID.flatMap { metadata.manifest[$0] }
                ?? metadata.manifest.values.first { $0.mediaType == "application/x-dtbncx+xml" }
            let encryption = MetadataXML()
            if let encrypted = entries["META-INF/encryption.xml"] {
                try EPUBFile.parse(encrypted, in: archive, into: encryption)
            }
            protectedPaths = encryption.protectedPaths
            if parts.contains(where: { encryption.protectedPaths.contains($0.path) }) {
                throw ReaderError.protectedEPUB
            }
        }
    }

    static func title(at url: URL) throws -> String? { try Package(url: url).title }

    static func document(at url: URL, title: String) throws -> TextDocument {
        let package = try Package(url: url)
        let navigation = NavigationXML(relativeTo: package.nav?.path ?? package.ncx?.path ?? "")
        if let table = package.nav ?? package.ncx {
            // The spine and XHTML headings remain usable when an optional TOC is malformed.
            try? parse(package.entries[table.path], in: package.archive, into: navigation)
        }
        var text = ""
        var offset = 0
        var chapters: [TextChapter] = []
        var illustrations: [Int: EPUBIllustration] = [:]
        for part in package.spine {
            try Task.checkCancellation()
            let section = XHTML(part: part.path, imageTypes: package.images, protectedPaths: package.protectedPaths)
            try parse(package.entries[part.path], in: package.archive, into: section)
            guard !section.text.isEmpty else { continue }
            if !text.isEmpty {
                text.append("\n\n")
                offset += 2
            }
            let headings = section.headings
            if headings.first?.id != 0 {
                let label = navigation.titles[part.path]
                    ?? section.title.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                    ?? headings.first?.title ?? title
                chapters.append(TextChapter(id: offset, title: label, isHeading: false))
            }
            for chapter in headings {
                chapters.append(TextChapter(id: offset + chapter.id, title: chapter.title, isHeading: true))
            }
            for (position, illustration) in section.illustrations {
                illustrations[offset + position] = illustration
            }
            text.append(section.text)
            offset += section.text.utf16.count
        }
        guard !text.isEmpty else { throw ReaderError.emptyBook }
        return TextDocument(text: text, title: title, suppliedChapters: chapters,
                            illustrations: illustrations, illustrationArchive: url)
    }

    static func image(_ image: EPUBIllustration, at url: URL) throws -> Data {
        let archive = try Archive(url: url, accessMode: .read, pathEncoding: nil)
        return try extract(archive[image.path], in: archive, limit: 24 * 1024 * 1024)
    }

    private static func parse(_ entry: Entry?, in archive: Archive, into delegate: XMLParserDelegate) throws {
        let parser = XMLParser(data: try extract(entry, in: archive, limit: 16 * 1024 * 1024))
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = delegate
        guard parser.parse() else { throw ReaderError.invalidEPUB }
    }

    private static func extract(_ entry: Entry?, in archive: Archive, limit: Int) throws -> Data {
        guard let entry, entry.type == .file, entry.uncompressedSize <= UInt64(limit) else {
            throw ReaderError.invalidEPUB
        }
        var data = Data()
        data.reserveCapacity(Int(entry.uncompressedSize))
        let checksum = try archive.extract(entry) { chunk in
            try Task.checkCancellation()
            guard chunk.count <= limit - data.count else { throw ReaderError.invalidEPUB }
            data.append(chunk)
        }
        guard checksum == entry.checksum, data.count == Int(entry.uncompressedSize) else {
            throw ReaderError.invalidEPUB
        }
        return data
    }

    // References are ZIP entry names. No path here is opened as a filesystem URL.
    private static func resolve(_ reference: String, relativeTo source: String = "") -> String? {
        let path = reference.split(omittingEmptySubsequences: false) { $0 == "#" || $0 == "?" }
            .first.map(String.init) ?? ""
        guard let decoded = path.removingPercentEncoding, !decoded.contains(":"),
              !decoded.contains("\\"), !decoded.contains("\0"), !decoded.hasPrefix("/") else { return nil }
        if decoded.isEmpty { return source.nilIfEmpty }
        var parts = Array(source.split(separator: "/").dropLast())
        for part in decoded.split(separator: "/") {
            if part == "." { continue }
            if part == ".." {
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            } else {
                parts.append(part)
            }
        }
        return parts.joined(separator: "/").nilIfEmpty
    }

    private static func localName(_ name: String) -> String {
        name.split(separator: ":").last.map { $0.lowercased() } ?? name.lowercased()
    }

    private final class MetadataXML: NSObject, XMLParserDelegate {
        let package: String
        var packagePath: String?
        var title = ""
        var manifest: [String: Item] = [:]
        var spine: [String] = []
        var navID: String?
        var tocID: String?
        var protectedPaths: Set<String> = []
        private var inTitle = false

        init(relativeTo path: String = "") { package = path }

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            switch EPUBFile.localName(element) {
            case "rootfile":
                if packagePath == nil { packagePath = attributes["full-path"] }
            case "title": inTitle = title.isEmpty
            case "item":
                guard let id = attributes["id"], let href = attributes["href"], let media = attributes["media-type"],
                      let path = EPUBFile.resolve(href, relativeTo: package) else { return }
                manifest[id] = Item(path: path, mediaType: media)
                if attributes["properties"]?.split(whereSeparator: \.isWhitespace).contains("nav") == true { navID = id }
            case "spine": tocID = attributes["toc"]
            case "itemref":
                if let id = attributes["idref"] { spine.append(id) }
            case "cipherreference":
                if let uri = attributes["URI"], let path = EPUBFile.resolve(uri) { protectedPaths.insert(path) }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inTitle { title += string }
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            if EPUBFile.localName(element) == "title" { inTitle = false }
        }
    }

    private final class NavigationXML: NSObject, XMLParserDelegate {
        let source: String
        var titles: [String: String] = [:]
        private var label = ""
        private var link: String?
        private var navDepth = 0
        private var depth = 0
        private var readsLabel = false

        init(relativeTo path: String) { source = path }

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            depth += 1
            switch EPUBFile.localName(element) {
            case "nav":
                if attributes["epub:type"]?.split(whereSeparator: \.isWhitespace).contains("toc") == true
                    || attributes["role"] == "doc-toc" { navDepth = depth }
            case "a" where navDepth != 0:
                label = ""
                link = attributes["href"]
                readsLabel = true
            case "text":
                if source.lowercased().hasSuffix(".ncx") { label = ""; readsLabel = true }
            case "content" where source.lowercased().hasSuffix(".ncx"):
                if let src = attributes["src"] { addTitle(for: src) }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if readsLabel { label += string }
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            switch EPUBFile.localName(element) {
            case "a" where navDepth != 0:
                if let link { addTitle(for: link) }
                link = nil
                readsLabel = false
            case "text": readsLabel = false
            default: break
            }
            if depth == navDepth { navDepth = 0 }
            depth -= 1
        }

        private func addTitle(for href: String) {
            let label = label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if let path = EPUBFile.resolve(href, relativeTo: source), titles[path] == nil, !label.isEmpty {
                titles[path] = label
            }
        }
    }

    private final class XHTML: NSObject, XMLParserDelegate {
        let part: String
        let imageTypes: [String: String]
        let protectedPaths: Set<String>
        var text = ""
        var title = ""
        var headings: [TextChapter] = []
        var illustrations: [Int: EPUBIllustration] = [:]
        private var offset = 0
        private var depth = 0
        private var ignoredDepth = 0
        private var headingStart: Int?
        private var headingTitle = ""
        private var inBody = false
        private var inTitle = false
        private var pendingSpace = false

        private static let block: Set<String> = [
            "address", "article", "aside", "blockquote", "br", "dd", "div", "dt", "figcaption",
            "figure", "footer", "header", "hr", "li", "main", "p", "pre", "section", "tr"
        ]
        private static let headings: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]
        private static let ignored: Set<String> = ["script", "style", "template", "iframe", "object", "audio", "video"]

        init(part: String, imageTypes: [String: String], protectedPaths: Set<String>) {
            self.part = part
            self.imageTypes = imageTypes
            self.protectedPaths = protectedPaths
        }

        func parser(_ parser: XMLParser, didStartElement qualified: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            depth += 1
            guard ignoredDepth == 0 else { return }
            let element = EPUBFile.localName(qualified)
            if element == "body" { inBody = true }
            if element == "title" && !inBody { inTitle = true }
            guard inBody else { return }
            if Self.ignored.contains(element) || attributes["hidden"] != nil {
                ignoredDepth = depth
                return
            }
            if Self.block.contains(element) { paragraphBreak() }
            if Self.headings.contains(element) {
                paragraphBreak()
                headingStart = offset
                headingTitle = ""
            }
            if element == "img" || element == "image" {
                let source = attributes["src"] ?? attributes["xlink:href"] ?? attributes["href"]
                let alt = attributes["alt"] ?? attributes["aria-label"] ?? ""
                if let source, let path = EPUBFile.resolve(source, relativeTo: part),
                   let media = imageTypes[path], !protectedPaths.contains(path) {
                    paragraphBreak()
                    illustrations[offset] = EPUBIllustration(path: path, mimeType: media, alt: alt)
                    append("\u{FFFC}")
                    paragraphBreak()
                } else if !alt.isEmpty {
                    self.parser(parser, foundCharacters: alt)
                }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inTitle { title += string }
            guard inBody, ignoredDepth == 0 else { return }
            if headingStart != nil { headingTitle += string }
            for scalar in string.unicodeScalars {
                if scalar == " " || scalar == "\t" || scalar == "\r" || scalar == "\n" {
                    pendingSpace = true
                } else {
                    if pendingSpace && !text.isEmpty && text.last != "\n" { append(" ") }
                    pendingSpace = false
                    text.unicodeScalars.append(scalar)
                    offset += scalar.value > 0xFFFF ? 2 : 1
                }
            }
        }

        func parser(_ parser: XMLParser, foundCDATA data: Data) {
            if let string = String(data: data, encoding: .utf8) { self.parser(parser, foundCharacters: string) }
        }

        func parser(_ parser: XMLParser, didEndElement qualified: String, namespaceURI: String?, qualifiedName: String?) {
            defer { depth -= 1 }
            if ignoredDepth != 0 {
                if depth == ignoredDepth { ignoredDepth = 0 }
                return
            }
            let element = EPUBFile.localName(qualified)
            if element == "title" { inTitle = false }
            if element == "body" { inBody = false }
            if Self.headings.contains(element), let start = headingStart {
                let label = headingTitle.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !label.isEmpty { headings.append(TextChapter(id: start, title: label, isHeading: true)) }
                headingStart = nil
                paragraphBreak()
            } else if inBody && Self.block.contains(element) {
                paragraphBreak()
            }
        }

        private func paragraphBreak() {
            pendingSpace = false
            if !text.isEmpty && text.last != "\n" { append("\n") }
        }

        private func append(_ string: String) {
            text.append(string)
            offset += string.utf16.count
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

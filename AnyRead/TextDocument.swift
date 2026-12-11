import Foundation

struct TextChapter: Codable, Identifiable, Sendable {
    let id: Int
    let title: String
    let isHeading: Bool
}

struct TextMatch: Identifiable, Sendable {
    let id: Int
    let length: Int
    let excerpt: String
}

struct ReaderTextWindow {
    let text: String
    let range: Range<Int>
    let headings: [Int]
    let illustrations: [String: String]
}

struct TextDocument: @unchecked Sendable {
    // A fixed, immutable UTF-16 representation for windows and search results.
    private let source: NSString
    let text: String
    let length: Int
    let chapters: [TextChapter]
    let illustrations: [Int: EPUBIllustration]
    let illustrationArchive: URL?

    init(text: String, title: String, suppliedChapters: [TextChapter]? = nil,
         illustrations: [Int: EPUBIllustration] = [:], illustrationArchive: URL? = nil) {
        self.text = text
        let source = text as NSString
        self.source = source
        self.illustrations = illustrations
        self.illustrationArchive = illustrationArchive
        length = source.length
        if let suppliedChapters, !suppliedChapters.isEmpty {
            chapters = suppliedChapters
            return
        }
        var chapters: [TextChapter] = []
        let fullRange = NSRange(location: 0, length: source.length)
        Self.heading.enumerateMatches(in: text, range: fullRange) { match, _, _ in
            guard let match, match.range.length <= 112 else { return }
            let range = match.range(at: 1)
            let title = source.substring(with: range).trimmingCharacters(in: .whitespaces)
            guard title.count <= 72 else { return }
            let displayTitle = title.replacing(##/^#{1,6}\s+/##, with: "")
            chapters.append(TextChapter(id: match.range.location, title: displayTitle, isHeading: true))
        }
        if chapters.first?.id != 0 {
            chapters.insert(TextChapter(id: 0, title: title, isHeading: false), at: 0)
        }
        self.chapters = chapters
    }

    private static let heading = try! NSRegularExpression(
        pattern: #"^[^\S\n]*((?:#{1,6}[^\S\n]+\S|第[^\S\n]*[0-9０-９零〇一二两兩三四五六七八九十百千万萬壹贰貳叁參肆伍陆陸柒捌玖拾佰仟]+[^\S\n]*[章节節卷部回篇集幕]|[0-9０-９]{1,5}[.．、](?![0-9０-９])|(?:序章|序言|前言|楔子|正文|尾声|尾聲|后记|後記|引言|附录|附錄|番外)(?=$|[\t \u3000：:·]))[^\n]{0,108})$"#,
        options: [.anchorsMatchLines, .useUnixLineSeparators]
    )

    enum DisplayRange: Equatable {
        case whole
        case scrolling(width: Int)
        case pages(width: Int)
    }

    func readerWindow(around offset: Int, display: DisplayRange) -> ReaderTextWindow {
        let offset = min(max(0, offset), length)
        let range: Range<Int>
        switch display {
        case .whole:
            range = 0..<length
        case .scrolling(let width):
            let lower = max(0, min(offset - width / 2, length - width))
            let upper = min(length, lower + width)
            range = windowBoundary(near: lower, forward: false)..<windowBoundary(near: upper, forward: true)
        case .pages(let width):
            // Snap both sides of a cut to the same boundary, including when turning back.
            let nominal = min(offset, max(0, length - 1)) / width * width
            let cut = windowBoundary(near: nominal, forward: true)
            if offset < cut {
                range = windowBoundary(near: max(0, nominal - width), forward: true)..<cut
            } else {
                range = cut..<windowBoundary(near: min(length, nominal + width), forward: true)
            }
        }
        let headings = chapters.filter { $0.isHeading && range.contains($0.id) }.map(\.id)
        let content = display == .whole ? text : source.substring(with: NSRange(range))
        return ReaderTextWindow(text: content, range: range, headings: headings, illustrations: imageLabels(in: range))
    }

    private func imageLabels(in range: Range<Int>) -> [String: String] {
        illustrations.reduce(into: [:]) { labels, entry in
            if range.contains(entry.key) { labels[String(entry.key)] = entry.value.alt }
        }
    }

    private func windowBoundary(near offset: Int, forward: Bool) -> Int {
        guard offset > 0, offset < length else { return offset }
        let probe = forward
            ? NSRange(location: offset, length: min(length - offset, 2048))
            : NSRange(location: max(0, offset - 2048), length: min(offset, 2048))
        let newline = source.range(of: "\n", options: forward ? [] : [.backwards], range: probe)
        if newline.location != NSNotFound { return NSMaxRange(newline) }
        let cluster = source.rangeOfComposedCharacterSequence(at: offset)
        return forward ? NSMaxRange(cluster) : cluster.location
    }

    func chapter(at offset: Int) -> TextChapter { chapters[chapterIndex(at: offset)] }

    func chapterIndex(at offset: Int) -> Int {
        var low = 0
        var high = chapters.count
        while low + 1 < high {
            let middle = (low + high) / 2
            if chapters[middle].id <= offset { low = middle } else { high = middle }
        }
        return low
    }

    func excerpt(at offset: Int, context: Int = 45, matchLength: Int = 0) -> String {
        let lower = max(0, min(offset, length) - context)
        let upper = min(length, offset + matchLength + context)
        guard upper > lower else { return "" }
        let range = source.rangeOfComposedCharacterSequences(for: NSRange(location: lower, length: upper - lower))
        return source.substring(with: range).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    func selectedExcerpt(offset: Int, length: Int) -> String {
        guard offset >= 0, offset < self.length, length > 0 else { return "" }
        let range = NSRange(location: offset, length: min(length, self.length - offset, 160))
        let composed = source.rangeOfComposedCharacterSequences(for: range)
        let excerpt = source.substring(with: composed).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return length > composed.length ? excerpt + "…" : excerpt
    }

    func matches(_ query: String) -> [TextMatch] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        var results: [TextMatch] = []
        var start = 0
        while start < length, !Task.isCancelled {
            let match = source.range(of: query, options: .caseInsensitive,
                                     range: NSRange(location: start, length: length - start))
            guard match.location != NSNotFound else { break }
            results.append(TextMatch(id: match.location, length: match.length,
                                     excerpt: excerpt(at: match.location, context: 22, matchLength: match.length)))
            start = NSMaxRange(match)
        }
        return results
    }
}

import Foundation
import SwiftUI

/// An image on the computer that an answer shows.
struct MarkdownImage: Hashable, Sendable {
    /// As written: absolute, below the home folder, or relative to the chat's folder.
    var path: String
    var name: String

    init(path: String, name: String) {
        self.path = path
        self.name = name
    }

    /// Nil for an image on the web. The parser makes a URL of whatever is written, so a path is taken back out of it.
    init?(_ url: URL, caption: String) {
        guard var path = url.absoluteString.removingPercentEncoding else { return nil }
        switch url.scheme?.lowercased() {
        case nil: break
        case "file"?:
            path = String(path.dropFirst("file://".count))
            if path.wholeMatch(of: #/\/[A-Za-z]:.*/#) != nil { path.removeFirst() }
        // `C:\a.png` reads as a URL of the scheme `C`.
        case let scheme? where scheme.count == 1: break
        default: return nil
        }
        guard !path.isEmpty else { return nil }
        self.init(path: path, name: caption.isEmpty ? RemotePath.lastComponent(of: path) : caption)
    }
}

/// Block structure of a Markdown answer, parsed off the main thread.
struct MarkdownBlock: Identifiable, Hashable, Sendable {
    struct ListItem: Identifiable, Hashable, Sendable {
        var id: Int
        var depth: Int
        var marker: String
        /// Set for task list items.
        var isChecked: Bool?
        var text: AttributedString
    }

    enum Content: Hashable, Sendable {
        case paragraph(AttributedString)
        case heading(level: Int, AttributedString)
        case code(language: String, text: String)
        case list([ListItem])
        case quote(AttributedString)
        case table(header: [AttributedString], rows: [[AttributedString]])
        case images([MarkdownImage])
        case rule
    }

    var id: Int
    var content: Content
}

enum Markdown {
    /// One line of plain text for a list row.
    static func plain(_ text: String) -> String {
        text.replacing(#/```+\w*|`|\*\*|^#+ /#, with: "").replacing(#/\*(?<words>[^*\s][^*]*)\*/#) { $0.words }.replacing(#/\s+/#, with: " ").trimmingCharacters(in: .whitespaces)
    }

    /// One line without markup or a dash left hanging at the end.
    static func title(_ text: String) -> String {
        plain(text).replacing(#/^(?:#+|[-*>])\s+|\s*[—–:-]+$/#, with: "")
    }

    static func inline(_ text: String) -> AttributedString {
        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .inlineOnlyPreservingWhitespace
        options.failurePolicy = .returnPartiallyParsedIfPossible
        guard var result = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        for run in result.runs where run.inlinePresentationIntent?.contains(.code) == true {
            result[run.range].swiftUI.backgroundColor = Theme.inlineCode
        }
        // Loading one from the web would tell its server that, and from where, the chat is read. A link leaves that to a tap.
        for run in result.runs {
            if let url = run.imageURL, ["http", "https"].contains(url.scheme?.lowercased()) { result[run.range].link = url }
        }
        return result
    }

    private static func image(_ run: AttributedString.Runs.Run, in text: AttributedString) -> MarkdownImage? {
        // The parser puts this character where a caption is missing.
        run.imageURL.flatMap { MarkdownImage($0, caption: String(text[run.range].characters).replacing("\u{FFFC}", with: "")) }
    }

    private static func images(in text: AttributedString) -> [MarkdownImage] { text.runs.compactMap { image($0, in: text) } }

    /// The text of a paragraph with the images between it, each on its own. Images side by side stay together.
    private static func split(_ paragraph: AttributedString) -> [MarkdownBlock.Content] {
        var parts: [MarkdownBlock.Content] = []
        var text = AttributedString()
        var row: [MarkdownImage] = []
        func flushText() {
            while let first = text.characters.first, first.isWhitespace { text.characters.removeFirst() }
            while let last = text.characters.last, last.isWhitespace { text.characters.removeLast() }
            if !text.characters.isEmpty { parts.append(.paragraph(text)) }
            text = AttributedString()
        }
        func flushRow() {
            if !row.isEmpty { parts.append(.images(row)) }
            row = []
        }
        for run in paragraph.runs {
            if let image = image(run, in: paragraph) {
                flushText()
                if !row.contains(image) { row.append(image) }
            } else {
                let piece = paragraph[run.range]
                if !piece.characters.allSatisfy(\.isWhitespace) { flushRow() }
                text += piece
            }
        }
        flushText()
        flushRow()
        return parts
    }

    static func parse(_ text: String, firstID: Int = 0) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [Substring] = []
        /// Images inside anything but a paragraph leave their caption there and follow it.
        func add(_ content: MarkdownBlock.Content, images: [MarkdownImage] = []) {
            blocks.append(MarkdownBlock(id: firstID + blocks.count, content: content))
            if !images.isEmpty { blocks.append(MarkdownBlock(id: firstID + blocks.count, content: .images(images))) }
        }
        func flush() {
            guard !paragraph.isEmpty else { return }
            let text = inline(paragraph.joined(separator: "\n"))
            if images(in: text).isEmpty { add(.paragraph(text)) } else { for part in split(text) { add(part) } }
            paragraph.removeAll()
        }

        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.drop { $0 == " " || $0 == "\t" }

            if let fence = Fence(trimmed) {
                flush()
                var body: [Substring] = []
                let indent = line.count - trimmed.count
                index += 1
                while index < lines.count, !fence.isClosed(by: lines[index]) {
                    body.append(lines[index].dropIndent(indent))
                    index += 1
                }
                add(.code(language: fence.language, text: body.joined(separator: "\n").replacing(/\n+$/, with: "")))
                index += 1
                continue
            }
            if trimmed.isEmpty {
                flush()
            } else if let (level, title) = heading(trimmed) {
                flush()
                let text = inline(title)
                add(.heading(level: level, text), images: images(in: text))
            } else if isRule(trimmed) {
                flush()
                add(.rule)
            } else if trimmed.first == ">" {
                flush()
                var quoted: [Substring] = []
                while index < lines.count {
                    let next = lines[index].drop { $0 == " " }
                    guard next.first == ">" else { break }
                    let body = next.dropFirst()
                    quoted.append(body.first == " " ? body.dropFirst() : body)
                    index += 1
                }
                let text = inline(quoted.joined(separator: "\n"))
                add(.quote(text), images: images(in: text))
                continue
            } else if paragraph.isEmpty, index + 1 < lines.count, trimmed.contains("|"), isTableDivider(lines[index + 1]) {
                let header = cells(trimmed)
                var rows: [[AttributedString]] = []
                index += 2
                while index < lines.count, lines[index].contains("|"), !lines[index].allSatisfy(\.isWhitespace) {
                    var row = cells(lines[index]).map(inline)
                    while row.count < header.count { row.append(AttributedString()) }
                    rows.append(Array(row.prefix(header.count)))
                    index += 1
                }
                add(.table(header: header.map(inline), rows: rows), images: rows.joined().flatMap(images(in:)))
                continue
            } else if listMarker(line) != nil {
                flush()
                var items: [(depth: Int, marker: String, checked: Bool?, text: [Substring])] = []
                while index < lines.count {
                    if let marker = listMarker(lines[index]) {
                        items.append((marker.depth, marker.marker, marker.checked, [marker.text]))
                    } else if !lines[index].allSatisfy(\.isWhitespace), lines[index].first == " ", Fence(lines[index].drop { $0 == " " }) == nil, !items.isEmpty {
                        items[items.count - 1].text.append(lines[index].drop { $0 == " " })
                    } else if lines[index].allSatisfy(\.isWhitespace), index + 1 < lines.count, listMarker(lines[index + 1]) != nil {
                        // A blank line between items does not end the list.
                    } else { break }
                    index += 1
                }
                let list = items.enumerated().map { offset, item in
                    MarkdownBlock.ListItem(id: offset, depth: item.depth, marker: item.marker, isChecked: item.checked, text: inline(item.text.joined(separator: "\n")))
                }
                add(.list(list), images: list.flatMap { images(in: $0.text) })
                continue
            } else {
                paragraph.append(line)
            }
            index += 1
        }
        flush()
        return blocks
    }

    private struct Fence {
        let character: Character
        let length: Int
        let language: String

        init?(_ line: Substring) {
            guard let first = line.first, first == "`" || first == "~" else { return nil }
            let length = line.prefix { $0 == first }.count
            guard length >= 3 else { return nil }
            let info = line.dropFirst(length).trimmingCharacters(in: .whitespaces)
            if first == "`", info.contains("`") { return nil }
            character = first
            self.length = length
            language = info.split(separator: " ").first.map(String.init) ?? ""
        }

        func isClosed(by line: Substring) -> Bool {
            let text = line.trimmingCharacters(in: .whitespaces)
            return text.count >= length && text.allSatisfy { $0 == character }
        }
    }

    private static func heading(_ line: Substring) -> (Int, String)? {
        let level = line.prefix { $0 == "#" }.count
        guard (1...6).contains(level), line.dropFirst(level).first == " " else { return nil }
        return (level, line.dropFirst(level).trimmingCharacters(in: CharacterSet(charactersIn: " #")))
    }

    private static func isRule(_ line: Substring) -> Bool {
        let marks = line.filter { !$0.isWhitespace }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    private static func isTableDivider(_ line: Substring) -> Bool {
        line.contains("-") && line.contains("|") && line.allSatisfy { "|-: \t".contains($0) }
    }

    private static func cells(_ line: Substring) -> [String] {
        var row = line.trimmingCharacters(in: .whitespaces)
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|"), !row.hasSuffix("\\|") { row.removeLast() }
        return row.replacing("\\|", with: "\u{0}").split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces).replacing("\u{0}", with: "|") }
    }

    private static func listMarker(_ line: Substring) -> (depth: Int, marker: String, checked: Bool?, text: Substring)? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        var rest = line.drop { $0 == " " || $0 == "\t" }
        var marker = "•"
        if let first = rest.first, "-*+".contains(first), rest.dropFirst().first == " " {
            rest = rest.dropFirst(2)
        } else {
            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            guard (1...9).contains(digits.count), let mark = rest.dropFirst(digits.count).first, mark == "." || mark == ")",
                  rest.dropFirst(digits.count + 1).first == " " else { return nil }
            marker = digits + "."
            rest = rest.dropFirst(digits.count + 2)
        }
        var checked: Bool?
        if rest.hasPrefix("[ ] ") { checked = false; rest = rest.dropFirst(4) } else if rest.lowercased().hasPrefix("[x] ") { checked = true; rest = rest.dropFirst(4) }
        return (min(indent / 2, 5), marker, checked, rest)
    }
}

private extension Substring {
    func dropIndent(_ count: Int) -> Substring {
        var rest = self
        for _ in 0..<count { if rest.first == " " { rest = rest.dropFirst() } else { break } }
        return rest
    }
}

/// Parses an answer while it is still arriving. Finished blocks are parsed
/// once; only the text after the last safe break is parsed again.
struct GrowingMarkdown: Sendable {
    private(set) var text = ""
    private var settled: [MarkdownBlock] = []
    private var settledEnd = "".startIndex

    mutating func append(_ more: String) { text += more }

    mutating func blocks() -> [MarkdownBlock] {
        let end = Self.safeBreak(in: text[settledEnd...])
        if let end, end > settledEnd {
            settled += Markdown.parse(String(text[settledEnd..<end]), firstID: settled.count)
            settledEnd = end
        }
        return settled + Markdown.parse(String(text[settledEnd...]), firstID: settled.count)
    }

    /// The last blank line that is outside a code fence and not inside a list.
    private static func safeBreak(in tail: Substring) -> Substring.Index? {
        var result: Substring.Index?
        var isFenced = false
        var previousBlank = false
        for line in tail.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.drop { $0 == " " }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { isFenced.toggle() }
            let startsPlain = line.first.map { $0.isLetter || $0 == "#" || $0 == "`" || $0 == "|" } ?? false
            if previousBlank, startsPlain, !isFenced || trimmed.hasPrefix("```") { result = line.startIndex }
            previousBlank = trimmed.isEmpty && !isFenced
        }
        return result
    }
}

import Foundation

/// Paths as the paired computer reports them, not as this device's file system
/// would read them. Only derived display strings are made here; raw paths are
/// sent back to the computer unchanged.
enum RemotePath {
    enum Style: Sendable { case posix, windows }

    /// The path itself usually settles the style. The ready platform only has to
    /// decide for relative names, where neither a drive nor a leading slash says.
    static func style(of path: String, platform: String = "") -> Style {
        if path.hasPrefix("\\") || isDrive(path) { return .windows }
        if path.hasPrefix("/") { return .posix }
        return platform == "win32" ? .windows : .posix
    }

    /// `App` for `/Users/me/App` or `C:\Users\me\App`; the root itself for a root.
    static func lastComponent(of path: String, platform: String = "") -> String {
        let parsed = parse(path, style: style(of: path, platform: platform))
        if let last = parsed.components.last { return last }
        switch parsed.root {
        case .none: return ""
        case .posix: return "/"
        case .rooted: return "\\"
        case .drive(let root): return root
        case .unc(let root): return root.split(separator: "\\").last.map(String.init) ?? root
        }
    }

    /// Appends a component or relative path using the base's own separators.
    /// POSIX backslashes are ordinary filename characters and stay untouched.
    static func join(_ base: String, _ component: String, platform: String = "") -> String {
        let style = style(of: base, platform: platform)
        let separator = style == .windows ? "\\" : "/"
        let parsed = parse(base, style: style)
        let extra = component.split(whereSeparator: { isSeparator($0, style: style) }).map(String.init)
        guard !extra.isEmpty else { return base }
        let prefix = rootString(parsed.root)
        let body = (parsed.components + extra).joined(separator: separator)
        if prefix.isEmpty { return body }
        return prefix.hasSuffix(separator) ? prefix + body : prefix + separator + body
    }

    /// Where a path written in a chat points, from the chat's folder and the person's home.
    static func absolute(_ path: String, in directory: String, home: String, platform: String = "") -> String {
        if path.hasPrefix("/") || path.hasPrefix("\\") || isDrive(path) { return path }
        if path == "~" || path.hasPrefix("~/") || path.hasPrefix("~\\") { return join(home, String(path.dropFirst(2)), platform: platform) }
        return join(directory, path.hasPrefix("./") ? String(path.dropFirst(2)) : path, platform: platform)
    }

    /// The part of `full` below `base`, for showing beside a search match.
    /// Anything outside `base` (or equal to it) is returned unchanged.
    static func relative(_ full: String, under base: String, platform: String = "") -> String {
        let style = style(of: full, platform: platform)
        let parsedFull = parse(full, style: style)
        let parsedBase = parse(base, style: style)
        guard sameRoot(parsedFull.root, parsedBase.root, style: style),
              parsedFull.components.count > parsedBase.components.count,
              zip(parsedFull.components, parsedBase.components).allSatisfy({ equal($0, $1, style: style) })
        else { return full }
        let separator = style == .windows ? "\\" : "/"
        return parsedFull.components.dropFirst(parsedBase.components.count).joined(separator: separator)
    }

    /// `~/Developer/App` instead of the whole path, only when `home` is a whole
    /// component prefix of `path`. `/Users/me` does not shorten `/Users/me2`.
    static func shortening(_ path: String, home: String, platform: String = "") -> String {
        guard !path.isEmpty, !home.isEmpty else { return path }
        let style = style(of: path, platform: platform)
        let parsedPath = parse(path, style: style)
        let parsedHome = parse(home, style: style)
        guard !parsedHome.components.isEmpty,
              sameRoot(parsedPath.root, parsedHome.root, style: style),
              parsedPath.components.count >= parsedHome.components.count,
              zip(parsedPath.components, parsedHome.components).allSatisfy({ equal($0, $1, style: style) })
        else { return path }
        let rest = parsedPath.components.dropFirst(parsedHome.components.count)
        guard !rest.isEmpty else { return "~" }
        let separator = style == .windows ? "\\" : "/"
        return "~" + separator + rest.joined(separator: separator)
    }

    /// `swift` for `View.swift`, `png` for `C:\Art\Photo.PNG`; no dot for hidden files.
    static func pathExtension(of name: String, platform: String = "") -> String {
        let last = lastComponent(of: name, platform: platform)
        let trimmed = last.drop(while: { $0 == "." })
        guard let dot = trimmed.lastIndex(of: ".") else { return "" }
        return String(trimmed[trimmed.index(after: dot)...])
    }

    // MARK: Parsing

    private enum Root: Equatable {
        case none
        /// `/`
        case posix
        /// `\` (Windows root-relative)
        case rooted
        /// `C:\` for an absolute drive path, or `C:` when drive-relative.
        case drive(String)
        /// `\\server\share`, or `\\server` when the share is missing.
        case unc(String)
    }

    private struct Parsed {
        var style: Style
        var root: Root
        var components: [String]
    }

    private static func parse(_ path: String, style: Style) -> Parsed {
        switch style {
        case .posix:
            let components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            return Parsed(style: .posix, root: path.hasPrefix("/") ? .posix : .none, components: components)
        case .windows:
            return parseWindows(path)
        }
    }

    private static func parseWindows(_ path: String) -> Parsed {
        let separators: Set<Character> = ["/", "\\"]
        if path.hasPrefix("\\\\") {
            let segments = path.split(whereSeparator: { separators.contains($0) }).map(String.init)
            let rootCount = min(segments.count, 2)
            let root = "\\\\" + segments.prefix(rootCount).joined(separator: "\\")
            return Parsed(style: .windows, root: .unc(root), components: Array(segments.dropFirst(rootCount)))
        }
        if path.hasPrefix("\\") || path.hasPrefix("/") {
            let components = path.split(whereSeparator: { separators.contains($0) }).map(String.init)
            return Parsed(style: .windows, root: .rooted, components: components)
        }
        if isDrive(path) {
            let drive = String(path.prefix(2))
            let rest = path.dropFirst(2)
            let components = rest.split(whereSeparator: { separators.contains($0) }).map(String.init)
            let absolute = rest.first.map { separators.contains($0) } ?? false
            // "C:\" keeps its separator; "C:" stays drive-relative, as path.win32 does.
            return Parsed(style: .windows, root: .drive(absolute ? drive + "\\" : drive), components: components)
        }
        let components = path.split(whereSeparator: { separators.contains($0) }).map(String.init)
        return Parsed(style: .windows, root: .none, components: components)
    }

    private static func rootString(_ root: Root) -> String {
        switch root {
        case .none: ""
        case .posix: "/"
        case .rooted: "\\"
        case .drive(let root), .unc(let root): root
        }
    }

    private static func sameRoot(_ a: Root, _ b: Root, style: Style) -> Bool {
        let left = rootString(a)
        let right = rootString(b)
        return style == .windows ? left.lowercased() == right.lowercased() : left == right
    }

    private static func equal(_ a: String, _ b: String, style: Style) -> Bool {
        style == .windows ? a.lowercased() == b.lowercased() : a == b
    }

    private static func isSeparator(_ character: Character, style: Style) -> Bool {
        character == "/" || (style == .windows && character == "\\")
    }

    private static func isDrive(_ path: String) -> Bool {
        let bytes = Array(path.utf8.prefix(2))
        guard bytes.count == 2, bytes[1] == UInt8(ascii: ":") else { return false }
        return (bytes[0] >= UInt8(ascii: "A") && bytes[0] <= UInt8(ascii: "Z"))
            || (bytes[0] >= UInt8(ascii: "a") && bytes[0] <= UInt8(ascii: "z"))
    }
}

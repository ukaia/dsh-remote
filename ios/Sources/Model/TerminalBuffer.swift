import Foundation

/// A small terminal screen: enough of xterm for shells, builds, and simple
/// full-screen programs. Colors are the 16 standard ones.
struct TerminalBuffer {
    struct Cell: Equatable {
        var character: Character = " "
        var color: UInt8 = 0
        var isBold = false
        var isInverse = false
    }

    struct Line: Identifiable, Equatable {
        let id: Int
        var cells: [Cell]
    }

    private(set) var columns: Int
    private(set) var rows: Int
    private(set) var lines: [Line] = []
    private(set) var cursor = (row: 0, column: 0)
    private var saved = (row: 0, column: 0)
    private var pen = Cell()
    private var top = 0
    private var bottom: Int
    private var wrapPending = false
    private var nextID = 0
    private var parser = Parser.ground
    private var parameters = ""
    /// The main screen, kept while a full-screen program is open.
    private var mainScreen: [Line]?
    private let historyLimit = 2000

    private enum Parser { case ground, escape, control, command, commandEscape, charset }

    init(columns: Int, rows: Int) {
        self.columns = max(columns, 2)
        self.rows = max(rows, 2)
        bottom = self.rows - 1
        for _ in 0..<self.rows { lines.append(blankLine()) }
    }

    /// The first line of the visible screen; everything before is history.
    private var base: Int { lines.count - rows }

    mutating func reset() { self = TerminalBuffer(columns: columns, rows: rows) }

    mutating func resize(columns: Int, rows: Int) {
        let columns = max(columns, 2), rows = max(rows, 2)
        guard columns != self.columns || rows != self.rows else { return }
        if columns != self.columns {
            for index in lines.indices {
                let count = lines[index].cells.count
                if count < columns { lines[index].cells += Array(repeating: Cell(), count: columns - count) } else { lines[index].cells.removeLast(count - columns) }
            }
        }
        self.columns = columns
        let absolute = min(base + cursor.row, lines.count - 1)
        // Like other terminals: a shorter screen first gives up the empty rows below the cursor.
        while lines.count > max(rows, absolute + 1), let last = lines.last, last.cells.allSatisfy({ $0 == Cell() }) { lines.removeLast() }
        while lines.count < rows { lines.append(blankLine()) }
        self.rows = rows
        cursor.row = min(max(absolute - base, 0), rows - 1)
        cursor.column = min(cursor.column, columns - 1)
        top = 0
        bottom = rows - 1
    }

    mutating func write(_ text: String) {
        for scalar in text.unicodeScalars { feed(scalar) }
        if mainScreen == nil, lines.count > rows + historyLimit { lines.removeFirst(lines.count - rows - historyLimit) }
    }

    private mutating func blankLine() -> Line {
        defer { nextID += 1 }
        return Line(id: nextID, cells: Array(repeating: Cell(), count: columns))
    }

    private mutating func feed(_ scalar: Unicode.Scalar) {
        switch parser {
        case .ground: ground(scalar)
        case .escape: escape(scalar)
        case .charset: parser = .ground
        case .control:
            if (0x40...0x7E).contains(scalar.value) {
                parser = .ground
                control(Character(scalar))
            } else if parameters.count < 64 { parameters.unicodeScalars.append(scalar) }
        case .command:
            if scalar.value == 0x07 { parser = .ground } else if scalar.value == 0x1B { parser = .commandEscape }
        case .commandEscape: parser = scalar == "\\" ? .ground : .command
        }
    }

    private mutating func ground(_ scalar: Unicode.Scalar) {
        switch scalar.value {
        case 0x1B: parser = .escape
        case 0x0A, 0x0B, 0x0C: lineFeed()
        case 0x0D: cursor.column = 0; wrapPending = false
        case 0x08: cursor.column = max(0, cursor.column - 1); wrapPending = false
        case 0x09: cursor.column = min(columns - 1, (cursor.column / 8 + 1) * 8)
        case 0..<0x20, 0x7F: break
        default: put(scalar)
        }
    }

    private mutating func put(_ scalar: Unicode.Scalar) {
        let row = base + cursor.row
        if scalar.properties.generalCategory == .nonspacingMark || scalar.value == 0x200D || (0xFE00...0xFE0F).contains(scalar.value) {
            let column = wrapPending ? cursor.column : max(0, cursor.column - 1)
            let joined = String(lines[row].cells[column].character) + String(scalar)
            if joined.count == 1, let character = joined.first { lines[row].cells[column].character = character }
            return
        }
        if wrapPending {
            cursor.column = 0
            lineFeed()
            wrapPending = false
        }
        var cell = pen
        cell.character = Character(scalar)
        lines[base + cursor.row].cells[cursor.column] = cell
        if cursor.column == columns - 1 { wrapPending = true } else { cursor.column += 1 }
    }

    private mutating func lineFeed() {
        wrapPending = false
        if cursor.row == bottom { scrollUp(1) } else if cursor.row < rows - 1 { cursor.row += 1 }
    }

    private mutating func scrollUp(_ count: Int) {
        for _ in 0..<min(count, rows) {
            if top == 0, bottom == rows - 1, mainScreen == nil { lines.append(blankLine()) } else {
                let line = blankLine()
                lines.remove(at: base + top)
                lines.insert(line, at: lines.count + 1 - rows + bottom)
            }
        }
    }

    private mutating func scrollDown(_ count: Int) {
        for _ in 0..<min(count, rows) {
            let line = blankLine()
            let start = base
            lines.remove(at: start + bottom)
            lines.insert(line, at: start + top)
        }
    }

    private mutating func escape(_ scalar: Unicode.Scalar) {
        parser = .ground
        switch scalar {
        case "[": parser = .control; parameters = ""
        case "]", "P", "_", "^": parser = .command
        case "(", ")", "*", "+", "#", "%": parser = .charset
        case "7": saved = cursor
        case "8": cursor = saved; wrapPending = false
        case "D": lineFeed()
        case "E": cursor.column = 0; lineFeed()
        case "M": if cursor.row == top { scrollDown(1) } else { cursor.row = max(0, cursor.row - 1) }
        case "c": reset()
        default: break
        }
    }

    private mutating func control(_ final: Character) {
        let isPrivate = parameters.hasPrefix("?")
        let numbers = parameters.drop { !$0.isNumber && $0 != ";" }.split(separator: ";", omittingEmptySubsequences: false)
            .map { Int($0.prefix { $0.isNumber }).map { min($0, 10_000) } }
        func number(_ index: Int, _ fallback: Int) -> Int { index < numbers.count ? max(numbers[index] ?? fallback, fallback == 0 ? 0 : 1) : fallback }
        let row = base + cursor.row
        if final != "m" { wrapPending = false }
        switch final {
        case "A": cursor.row = max(0, cursor.row - number(0, 1))
        case "B", "e": cursor.row = min(rows - 1, cursor.row + number(0, 1))
        case "C", "a": cursor.column = min(columns - 1, cursor.column + number(0, 1))
        case "D": cursor.column = max(0, cursor.column - number(0, 1))
        case "E": cursor = (min(rows - 1, cursor.row + number(0, 1)), 0)
        case "F": cursor = (max(0, cursor.row - number(0, 1)), 0)
        case "G", "`": cursor.column = min(columns, number(0, 1)) - 1
        case "d": cursor.row = min(rows, number(0, 1)) - 1
        case "H", "f": cursor = (min(rows, number(0, 1)) - 1, min(columns, number(1, 1)) - 1)
        case "J":
            let mode = number(0, 0)
            if mode == 0 { erase(row, from: cursor.column); for line in row + 1..<max(row + 1, lines.count) { erase(line, from: 0) } }
            if mode == 1 { for line in base..<row { erase(line, from: 0) }; erase(row, from: 0, through: cursor.column) }
            if mode >= 2 { for line in base..<lines.count { erase(line, from: 0) } }
            if mode == 3, mainScreen == nil { lines.removeFirst(base) }
        case "K":
            switch number(0, 0) {
            case 0: erase(row, from: cursor.column)
            case 1: erase(row, from: 0, through: cursor.column)
            default: erase(row, from: 0)
            }
        case "X": erase(row, from: cursor.column, through: cursor.column + number(0, 1) - 1)
        case "P":
            let count = min(number(0, 1), columns - cursor.column)
            lines[row].cells.removeSubrange(cursor.column..<cursor.column + count)
            lines[row].cells += Array(repeating: Cell(), count: count)
        case "@":
            let count = min(number(0, 1), columns - cursor.column)
            lines[row].cells.insert(contentsOf: Array(repeating: Cell(), count: count), at: cursor.column)
            lines[row].cells.removeLast(count)
        case "L", "M":
            guard (top...bottom).contains(cursor.row) else { return }
            let edge = top
            top = cursor.row
            if final == "L" { scrollDown(number(0, 1)) } else {
                for _ in 0..<min(number(0, 1), rows) {
                    let line = blankLine()
                    let start = base
                    lines.remove(at: start + top)
                    lines.insert(line, at: start + bottom)
                }
            }
            top = edge
        case "S": scrollUp(number(0, 1))
        case "T": scrollDown(number(0, 1))
        case "r":
            let first = number(0, 1) - 1, last = min(rows, number(1, rows)) - 1
            if !isPrivate, first < last { top = first; bottom = last; cursor = (0, 0) }
        case "s": saved = cursor
        case "u": cursor = saved
        case "m": if !isPrivate { style(numbers.map { $0 ?? 0 }) }
        case "h", "l": if isPrivate, numbers.contains(where: { $0 == 1049 || $0 == 47 || $0 == 1047 }) { switchScreen(toAlternate: final == "h") }
        default: break
        }
    }

    private mutating func switchScreen(toAlternate: Bool) {
        if toAlternate, mainScreen == nil {
            mainScreen = lines
            saved = cursor
            lines = []
            for _ in 0..<rows { lines.append(blankLine()) }
            cursor = (0, 0)
        } else if !toAlternate, let main = mainScreen {
            lines = main
            mainScreen = nil
            for index in lines.indices where lines[index].cells.count != columns {
                lines[index].cells = Array((lines[index].cells + Array(repeating: Cell(), count: columns)).prefix(columns))
            }
            while lines.count < rows { lines.append(blankLine()) }
            cursor = (min(saved.row, rows - 1), min(saved.column, columns - 1))
        }
        top = 0
        bottom = rows - 1
    }

    private mutating func erase(_ row: Int, from start: Int, through end: Int = .max) {
        guard lines.indices.contains(row), start < columns else { return }
        for column in start...max(start, min(end, columns - 1)) { lines[row].cells[column] = Cell() }
    }

    private mutating func style(_ codes: [Int]) {
        var index = 0
        let codes = codes.isEmpty ? [0] : codes
        while index < codes.count {
            switch codes[index] {
            case 0: pen = Cell()
            case 1: pen.isBold = true
            case 22: pen.isBold = false
            case 7: pen.isInverse = true
            case 27: pen.isInverse = false
            case 30...37: pen.color = UInt8(codes[index] - 29)
            case 90...97: pen.color = UInt8(codes[index] - 81)
            case 39: pen.color = 0
            case 38:
                // 256-color and RGB: use the standard color when it is one.
                if index + 2 < codes.count, codes[index + 1] == 5 { pen.color = codes[index + 2] < 16 ? UInt8(max(codes[index + 2], 0) + 1) : 0; index += 2 } else { index += 4 }
            case 48: index += index + 1 < codes.count && codes[index + 1] == 5 ? 2 : 4
            default: break
            }
            index += 1
        }
    }
}

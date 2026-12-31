import Foundation

/// A JSON value. DSH's API is large and moves between releases, so the app
/// reads the fields it needs and ignores everything else instead of failing
/// to decode a whole response over one new field.
@dynamicMemberLookup
enum JSON: Sendable, Hashable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    subscript(dynamicMember key: String) -> JSON { self[key] }

    subscript(key: String) -> JSON {
        if case .object(let fields) = self { fields[key] ?? .null } else { .null }
    }

    var string: String? { if case .string(let value) = self { value } else { nil } }
    var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
    var double: Double? { if case .number(let value) = self { value } else { nil } }
    var int: Int? { double.flatMap { Int(exactly: $0.rounded()) } }
    var array: [JSON] { if case .array(let value) = self { value } else { [] } }
    var object: [String: JSON] { if case .object(let value) = self { value } else { [:] } }
    var isNull: Bool { self == .null }

    /// DSH timestamps are milliseconds since 1970, or ISO 8601 text.
    var date: Date? {
        switch self {
        case .number(let milliseconds): Date(timeIntervalSince1970: milliseconds / 1000)
        case .string(let text): try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: text.contains(".")))
        default: nil
        }
    }

    /// Names in DSH are either plain text or a map from language to text.
    var localized: String? {
        if let string { return string }
        let translations = object
        for language in Locale.preferredLanguages {
            let code = Locale(identifier: language).language.languageCode?.identifier ?? language
            if let match = translations[code]?.string { return match }
        }
        return translations["en"]?.string ?? translations.values.lazy.compactMap(\.string).first
    }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(floatLiteral value: Double) { self = .number(value) }
    init(arrayLiteral elements: JSON...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, JSON)...) { self = .object(Dictionary(elements) { $1 }) }
    init(_ value: String) { self = .string(value) }
    init(_ value: Int) { self = .number(Double(value)) }

    /// An object without the entries that have no value.
    init(compact fields: [String: JSON?]) { self = .object(fields.compactMapValues { $0 }.filter { !$0.value.isNull }) }
}

extension JSON {
    init(data: Data) throws {
        self.init(foundation: try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed))
    }

    init?(text: String) {
        guard let value = try? JSON(data: Data(text.utf8)) else { return nil }
        self = value
    }

    private init(foundation value: Any) {
        switch value {
        case let value as NSString: self = .string(value as String)
        case let value as NSNumber:
            self = CFGetTypeID(value) == CFBooleanGetTypeID() ? .bool(value.boolValue) : .number(value.doubleValue)
        case let value as NSArray: self = .array(value.map { JSON(foundation: $0) })
        case let value as NSDictionary:
            var fields = [String: JSON](minimumCapacity: value.count)
            for (key, item) in value { if let key = key as? String { fields[key] = JSON(foundation: item) } }
            self = .object(fields)
        default: self = .null
        }
    }

    private var foundation: Any {
        switch self {
        case .null: NSNull()
        case .bool(let value): value
        case .number(let value):
            if let whole = Int64(exactly: value) { whole } else { value }
        case .string(let value): value
        case .array(let value): value.map(\.foundation)
        case .object(let value): value.mapValues(\.foundation)
        }
    }

    func encoded(pretty: Bool = false) -> Data {
        let options: JSONSerialization.WritingOptions = pretty
            ? [.fragmentsAllowed, .prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            : [.fragmentsAllowed, .withoutEscapingSlashes]
        return (try? JSONSerialization.data(withJSONObject: foundation, options: options)) ?? Data("null".utf8)
    }

    var prettyText: String { String(decoding: encoded(pretty: true), as: UTF8.self) }
}

import Foundation

/// Providers answer with status codes and nested JSON. This says the same in one plain
/// sentence and keeps the original for the person who wants it.
enum ModelError {
    static func explain(_ message: String, code: String? = nil, at date: Date? = nil) -> (text: String, details: String?) {
        if ["UNKNOWN_MODEL", "NO_ADAPTER"].contains(code) {
            return (String(localized: "This model isn't available. Choose another one, then try again."), message)
        }
        let lowered = message.lowercased()
        func has(_ words: String...) -> Bool { words.contains { lowered.contains($0) } }
        // A bare number can be anything, so a status counts only where providers put one.
        let statuses = message.matches(of: /(?:^|\[|status(?: code)?:? ?)([45]\d\d)\b/).map { String($0.1) }
        func status(_ code: Int) -> Bool { statuses.contains(String(code)) }

        if status(429) || has("rate_limit", "rate limit") {
            guard let wait = resetDelay(in: message) else { return (String(localized: "You've reached this model's rate limit. Try again later, or choose another model."), message) }
            let end = (date ?? .now).addingTimeInterval(wait)
            let isSameDay = Calendar.current.isDate(end, inSameDayAs: date ?? .now)
            let time = end.formatted(isSameDay ? .dateTime.hour().minute() : .dateTime.weekday().hour().minute())
            return (String(localized: "You've reached this model's rate limit. You can try again after \(time), or choose another model."), message)
        }
        if has("insufficient balance", "insufficient_quota", "credit balance") || status(402) { return (String(localized: "This provider's account is out of credit."), message) }
        if has("invalid api key", "invalid_api_key", "authentication_error", "invalid x-api-key") || status(401) { return (String(localized: "The provider didn't accept the API key. Check it in Settings, under Models and Keys."), message) }
        if has("overloaded") || status(529) { return (String(localized: "The model is overloaded right now. Try again in a moment."), message) }
        if message.contains("{"), let inner = innerMessage(in: message) { return (inner, message) }
        return (message, nil)
    }

    /// "reset after 1h 13m 41s" in seconds.
    static func resetDelay(in message: String) -> TimeInterval? {
        guard let match = message.firstMatch(of: /reset after\s+((?:\d+\s*[dhms]\s*)+)/.ignoresCase()) else { return nil }
        let scale: [Substring: Double] = ["d": 86_400, "h": 3600, "m": 60, "s": 1]
        return match.1.matches(of: /(\d+)\s*([dhms])/).reduce(0) { $0 + (Double($1.1) ?? 0) * (scale[$1.2] ?? 0) }
    }

    /// The innermost "message" of JSON that may itself be quoted inside JSON.
    static func innerMessage(in message: String) -> String? {
        let plain = message.replacing(/\\+"/, with: "\"")
        let found = plain.matches(of: /"message"\s*:\s*"([^"{\[]+)"/).last?.1.trimmingCharacters(in: .whitespaces)
        return found?.isEmpty == false ? found : nil
    }
}

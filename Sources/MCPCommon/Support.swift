import Foundation
import MCP

// MARK: - Errors

public enum ToolError: Error, CustomStringConvertible {
    case invalid(String)
    case notFound(String)
    case access(String)
    case failed(String)

    public var description: String {
        switch self {
        case .invalid(let m): return "Invalid input: \(m)"
        case .notFound(let m): return "Not found: \(m)"
        case .access(let m): return "No access: \(m)"
        case .failed(let m): return "Failed: \(m)"
        }
    }
}

// MARK: - Arguments

/// Typed access to tool call arguments.
public struct Args {
    public let raw: [String: Value]

    public init(_ raw: [String: Value]) { self.raw = raw }

    /// True when the key was sent at all (including as null).
    public func has(_ key: String) -> Bool { raw[key] != nil }

    /// True when the key was sent as null or as an empty string, meaning "clear this field".
    public func isClear(_ key: String) -> Bool {
        guard let v = raw[key] else { return false }
        if case .null = v { return true }
        if let s = v.stringValue, s.trimmingCharacters(in: .whitespaces).isEmpty { return true }
        return false
    }

    public func string(_ key: String) throws -> String? {
        guard let v = raw[key] else { return nil }
        if case .null = v { return nil }
        guard let s = v.stringValue else { throw ToolError.invalid("'\(key)' must be a string") }
        return s
    }

    /// A list of strings; a single string is accepted as a one-element list.
    public func stringList(_ key: String) throws -> [String]? {
        guard let v = raw[key] else { return nil }
        if case .null = v { return nil }
        if let s = v.stringValue { return s.isEmpty ? [] : [s] }
        guard case .array(let items) = v else { throw ToolError.invalid("'\(key)' must be a list of strings") }
        return try items.map {
            guard let s = $0.stringValue else { throw ToolError.invalid("'\(key)' must be a list of strings") }
            return s
        }
    }

    public func requiredString(_ key: String) throws -> String {
        guard let s = try string(key), !s.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ToolError.invalid("'\(key)' is required")
        }
        return s
    }

    public func bool(_ key: String) throws -> Bool? {
        guard let v = raw[key] else { return nil }
        if case .null = v { return nil }
        if let b = v.boolValue { return b }
        if let s = v.stringValue?.lowercased() {
            if s == "true" { return true }
            if s == "false" { return false }
        }
        throw ToolError.invalid("'\(key)' must be true or false")
    }

    public func int(_ key: String) throws -> Int? {
        guard let v = raw[key] else { return nil }
        if case .null = v { return nil }
        if let i = v.intValue { return i }
        if let d = v.doubleValue, d.rounded() == d { return Int(d) }
        if let s = v.stringValue, let i = Int(s) { return i }
        throw ToolError.invalid("'\(key)' must be an integer")
    }
}

// MARK: - Dates

public enum DateInput {
    /// A calendar day without a time (all-day).
    case day(DateComponents)
    /// A specific moment.
    case time(Date)

    public var isDay: Bool { if case .day = self { return true }; return false }
}

public enum Dates {
    public static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone.current
        return c
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = TimeZone.current
        f.dateFormat = format
        f.isLenient = false
        return f
    }

    private static let localFormats = [
        "yyyy-MM-dd HH:mm",
        "yyyy-MM-dd HH:mm:ss",
        "yyyy-MM-dd'T'HH:mm",
        "yyyy-MM-dd'T'HH:mm:ss",
    ]

    public static let accepted =
        "'YYYY-MM-DD' (all-day), 'YYYY-MM-DD HH:mm' (local time) or ISO 8601 with time zone"

    public static func parse(_ input: String, field: String) throws -> DateInput {
        let s = input.trimmingCharacters(in: .whitespaces)

        if s.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil {
            let parts = s.split(separator: "-").compactMap { Int($0) }
            let comps = DateComponents(year: parts[0], month: parts[1], day: parts[2])
            // Reject impossible days such as 2026-02-31.
            guard let date = calendar.date(from: comps),
                calendar.dateComponents([.year, .month, .day], from: date) == comps
            else { throw ToolError.invalid("'\(field)' is not a valid date: \(input)") }
            return .day(comps)
        }

        for format in localFormats {
            if let d = formatter(format).date(from: s) { return .time(d) }
        }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: s) { return .time(d) }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return .time(d) }

        throw ToolError.invalid("'\(field)' has an unknown format: \(input). Use \(accepted).")
    }

    public static func startOfDay(_ comps: DateComponents) -> Date {
        calendar.date(from: DateComponents(year: comps.year, month: comps.month, day: comps.day))!
    }

    /// Start of the given input: midnight for a day, the moment itself otherwise.
    public static func start(_ input: DateInput) -> Date {
        switch input {
        case .day(let c): return startOfDay(c)
        case .time(let d): return d
        }
    }

    /// Exclusive end of the given input: the following midnight for a day.
    public static func endExclusive(_ input: DateInput) -> Date {
        switch input {
        case .day(let c): return calendar.date(byAdding: .day, value: 1, to: startOfDay(c))!
        case .time(let d): return d
        }
    }

    public static func formatDay(_ date: Date) -> String { formatter("yyyy-MM-dd").string(from: date) }
    public static func formatLocal(_ date: Date) -> String { formatter("yyyy-MM-dd HH:mm").string(from: date) }

    public static func formatISO(_ date: Date) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        iso.timeZone = TimeZone.current
        return iso.string(from: date)
    }
}

// MARK: - Output

public enum Output {
    public static func json(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
            let data = try? JSONSerialization.data(
                withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return "\(object)" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Logs to stderr. stdout is reserved for the JSON-RPC stream.
public func log(_ message: String) {
    FileHandle.standardError.write(Data("[\(ProcessInfo.processInfo.processName)] \(message)\n".utf8))
}

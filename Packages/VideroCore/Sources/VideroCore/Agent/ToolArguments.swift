import Foundation

public func agentJSONString(_ obj: Any) -> String? {
    guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return nil }
    return String(data: data, encoding: .utf8)
}

/// Throws if `entry` carries any keys outside `allowed`. `path` prefixes the error (e.g. "entries[3]").
public func validateUnknownKeys(_ entry: [String: Any], allowed: Set<String>, path: String) throws {
    let unknown = Set(entry.keys).subtracting(allowed)
    guard unknown.isEmpty else {
        let allowedFields = allowed.isEmpty ? "none" : allowed.sorted().joined(separator: ", ")
        throw ToolError("\(path): unknown field(s) '\(unknown.sorted().joined(separator: "', '"))'. Allowed: \(allowedFields).")
    }
}

public protocol DecodableToolArgs: Decodable {
    static var allowedKeys: Set<String> { get }
}

public func decodeToolArgs<T: DecodableToolArgs>(_ dict: [String: Any], path: String) throws -> T {
    try validateUnknownKeys(dict, allowed: T.allowedKeys, path: path)
    if let badPath = firstNonFiniteNumberPath(in: dict, path: path) {
        throw ToolError("\(badPath): value must be finite")
    }
    let data: Data
    do { data = try JSONSerialization.data(withJSONObject: dict) }
    catch { throw ToolError("\(path): could not re-serialize args (\(error.localizedDescription))") }
    do {
        return try JSONDecoder().decode(T.self, from: data)
    } catch let e as DecodingError {
        throw ToolError(formatDecodingError(e, path: path))
    } catch {
        throw ToolError("\(path): \(error.localizedDescription)")
    }
}

private func firstNonFiniteNumberPath(in value: Any, path: String) -> String? {
    if let d = value as? Double, !d.isFinite { return path }
    if let n = value as? NSNumber, !n.doubleValue.isFinite { return path }
    if let arr = value as? [Any] {
        for (i, v) in arr.enumerated() {
            if let p = firstNonFiniteNumberPath(in: v, path: "\(path)[\(i)]") { return p }
        }
    }
    if let dict = value as? [String: Any] {
        for (k, v) in dict {
            if let p = firstNonFiniteNumberPath(in: v, path: "\(path).\(k)") { return p }
        }
    }
    return nil
}

private func formatDecodingError(_ error: DecodingError, path: String) -> String {
    func prefix(_ ctx: DecodingError.Context) -> String {
        let trail = ctx.codingPath.map { k in
            k.intValue.map { "[\($0)]" } ?? ".\(k.stringValue)"
        }.joined()
        return path + trail
    }
    switch error {
    case .keyNotFound(let key, let ctx):
        return "\(prefix(ctx)): missing required field '\(key.stringValue)'"
    case .typeMismatch(let type, let ctx):
        return "\(prefix(ctx)): expected \(type), got something else"
    case .valueNotFound(let type, let ctx):
        return "\(prefix(ctx)): missing required \(type) value"
    case .dataCorrupted(let ctx):
        return "\(prefix(ctx)): \(ctx.debugDescription)"
    @unknown default:
        return "\(path): \(error.localizedDescription)"
    }
}

public func parseColorHex(_ hex: String?, path: String) throws -> TextStyle.RGBA? {
    guard let hex else { return nil }
    guard let c = TextStyle.RGBA(hex: hex) else {
        throw ToolError("\(path): invalid color '\(hex)'. Expected '#RGB', '#RRGGBB', or '#RRGGBBAA'.")
    }
    return c
}

public func parseAlignment(_ raw: String?, path: String) throws -> TextStyle.Alignment? {
    guard let raw else { return nil }
    guard let a = TextStyle.Alignment(rawValue: raw) else {
        throw ToolError("\(path): invalid alignment '\(raw)'. Expected 'left', 'center', or 'right'.")
    }
    return a
}

public func isJSONBoolean(_ value: Any) -> Bool {
    guard let number = value as? NSNumber else { return value is Bool }
    // JSON numbers never decode as chars, so "c" is only ever a Bool on every Foundation.
    return String(cString: number.objCType) == "c"
}

// Untrusted Double→Int: nil on NaN/Inf/overflow instead of trapping.
public func safeInt(_ d: Double) -> Int? { Int(exactly: d.rounded(.towardZero)) }

/// Strict JSON integer parsing for identifiers and indexes. Unlike `Dictionary.int`,
/// this rejects fractional numbers and numeric strings.
public func exactJSONInt(_ raw: Any?) -> Int? {
    guard let raw, !isJSONBoolean(raw) else { return nil }
    if let value = raw as? Int { return value }
    guard let value = (raw as? NSNumber)?.doubleValue else { return nil }
    return Int(exactly: value)
}

// Clamp before converting so the Int(...) can't overflow.
public func clampInt(_ d: Double, min lo: Int, max hi: Int) -> Int {
    if d.isNaN || d <= Double(lo) { return lo }
    if d >= Double(hi) { return hi }
    return Int(d.rounded())
}

extension Dictionary where Key == String, Value == Any {
    public func string(_ key: String) -> String? {
        if let v = self[key] as? String, !v.isEmpty { return v }
        return nil
    }
    public func int(_ key: String) -> Int? {
        guard let raw = self[key], !isJSONBoolean(raw) else { return nil }
        if let v = raw as? Int { return v }
        if let v = raw as? Double { return safeInt(v) }
        if let v = raw as? NSNumber { return safeInt(v.doubleValue) }
        if let v = raw as? String { return Int(v) }
        return nil
    }
    public func double(_ key: String) -> Double? {
        guard let raw = self[key], !isJSONBoolean(raw) else { return nil }
        if let v = raw as? Double { return v }
        if let v = raw as? Int { return Double(v) }
        if let v = raw as? NSNumber { return v.doubleValue }
        if let v = raw as? String { return Double(v) }
        return nil
    }
    public func bool(_ key: String) -> Bool? {
        if let v = self[key] as? Bool { return v }
        if let v = self[key] as? NSNumber { return v.boolValue }
        if let v = self[key] as? String { return Bool(v) }
        return nil
    }
    public func stringArray(_ key: String) -> [String] {
        (self[key] as? [Any])?.compactMap { $0 as? String } ?? []
    }
    public func requireString(_ key: String) throws -> String {
        guard let v = self[key] as? String else { throw ToolError("Missing required argument: \(key)") }
        return v
    }
    public func requireInt(_ key: String) throws -> Int {
        guard let v = int(key) else { throw ToolError("Missing required argument: \(key)") }
        return v
    }
}

public func roundJSONFloatingPointNumbers(_ value: Any, toPlaces places: Int) -> Any {
    if let dict = value as? [String: Any] {
        return dict.mapValues { roundJSONFloatingPointNumbers($0, toPlaces: places) }
    }
    if let array = value as? [Any] {
        return array.map { roundJSONFloatingPointNumbers($0, toPlaces: places) }
    }
    if let number = value as? NSNumber, !isJSONBoolean(number) {
        let type = String(cString: number.objCType)
        guard type == "d" || type == "f" else { return number }
        let double = number.doubleValue
        return double.isFinite ? double.jsonRounded(toPlaces: places) : NSNull()
    }
    return value
}

extension Double {
    public func jsonRounded(toPlaces places: Int) -> NSDecimalNumber {
        NSDecimalNumber(value: self).rounding(accordingToBehavior:
            NSDecimalNumberHandler(roundingMode: .plain, scale: Int16(places),
                raiseOnExactness: false, raiseOnOverflow: false,
                raiseOnUnderflow: false, raiseOnDivideByZero: false))
    }
}

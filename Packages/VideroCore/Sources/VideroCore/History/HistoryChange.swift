import Foundation

/// One step from a project state to the next. Arrays of objects with an `id` are addressed by id.
public struct HistoryChange: Codable, Sendable, Equatable {
    public enum Operation: String, Codable, Sendable {
        /// Sets `value` at `path`, adding the key if it is new.
        case set
        case remove
        /// Rebuilds the id array at `path` in the order of `ids`, taking `added` for ids it did not have.
        case reorder
    }

    public enum PathSegment: Codable, Sendable, Equatable, Hashable {
        case key(String)
        case id(String)

        public init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let key = try? c.decode(String.self) {
                self = .key(key)
            } else {
                self = .id(try c.decode([String: String].self)["id"] ?? "")
            }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .key(let key): try c.encode(key)
            case .id(let id): try c.encode(["id": id])
            }
        }
    }

    public var op: Operation
    public var path: [PathSegment]
    public var value: JSONValue?
    public var ids: [String]?
    public var added: [String: JSONValue]?

    public init(op: Operation, path: [PathSegment], value: JSONValue? = nil, ids: [String]? = nil, added: [String: JSONValue]? = nil) {
        self.op = op
        self.path = path
        self.value = value
        self.ids = ids
        self.added = added
    }
}

public struct HistoryChangeError: Error, Equatable {
    public let path: [HistoryChange.PathSegment]
}

extension HistoryChange {
    /// The changes that turn `old` into `new`; empty when they are equal.
    public static func diff(from old: JSONValue, to new: JSONValue) -> [HistoryChange] {
        var changes: [HistoryChange] = []
        diff(old, new, at: [], into: &changes)
        return changes
    }

    private static func diff(_ old: JSONValue, _ new: JSONValue, at path: [PathSegment], into changes: inout [HistoryChange]) {
        guard old != new else { return }
        switch (old, new) {
        case let (.object(a), .object(b)):
            for key in a.keys.sorted() where b[key] == nil {
                changes.append(HistoryChange(op: .remove, path: path + [.key(key)]))
            }
            for key in b.keys.sorted() {
                guard let after = b[key] else { continue }
                if let before = a[key] {
                    diff(before, after, at: path + [.key(key)], into: &changes)
                } else {
                    changes.append(HistoryChange(op: .set, path: path + [.key(key)], value: after))
                }
            }
        case let (.array(a), .array(b)):
            guard let oldIds = ids(of: a), let newIds = ids(of: b) else {
                changes.append(HistoryChange(op: .set, path: path, value: new))
                return
            }
            let oldById = Dictionary(uniqueKeysWithValues: zip(oldIds, a))
            if oldIds != newIds {
                let added = zip(newIds, b).filter { oldById[$0.0] == nil }
                changes.append(HistoryChange(
                    op: .reorder, path: path, ids: newIds,
                    added: Dictionary(uniqueKeysWithValues: added.map { ($0.0, $0.1) })
                ))
            }
            for (id, after) in zip(newIds, b) {
                guard let before = oldById[id] else { continue }
                diff(before, after, at: path + [.id(id)], into: &changes)
            }
        default:
            changes.append(HistoryChange(op: .set, path: path, value: new))
        }
    }

    /// Element ids when every element is an object with a unique string `id`; nil otherwise.
    private static func ids(of array: [JSONValue]) -> [String]? {
        var ids: [String] = []
        var seen = Set<String>()
        for element in array {
            guard case .object(let object) = element, case .string(let id)? = object["id"], seen.insert(id).inserted else {
                return nil
            }
            ids.append(id)
        }
        return ids
    }

    /// Replays changes in order; throws when a path no longer exists.
    public static func apply(_ changes: [HistoryChange], to value: JSONValue) throws -> JSONValue {
        try changes.reduce(value) { value, change in
            let updated = try update(value, at: change.path[...]) { current in
                switch change.op {
                case .set:
                    return change.value ?? .null
                case .remove:
                    return nil
                case .reorder:
                    guard case .array(let elements)? = current, let order = change.ids,
                          let currentIds = ids(of: elements) else { throw HistoryChangeError(path: change.path) }
                    let byId = Dictionary(uniqueKeysWithValues: zip(currentIds, elements))
                    return .array(try order.map { id in
                        guard let element = byId[id] ?? change.added?[id] else { throw HistoryChangeError(path: change.path) }
                        return element
                    })
                }
            }
            guard let updated else { throw HistoryChangeError(path: change.path) }
            return updated
        }
    }

    private static func update(
        _ value: JSONValue?, at path: ArraySlice<PathSegment>, _ body: (JSONValue?) throws -> JSONValue?
    ) throws -> JSONValue? {
        guard let segment = path.first else { return try body(value) }
        let rest = path.dropFirst()
        switch (segment, value) {
        case let (.key(key), .object(object)?):
            var object = object
            object[key] = try update(object[key], at: rest, body)
            return .object(object)
        case let (.id(id), .array(elements)?):
            guard let index = elements.firstIndex(where: {
                guard case .object(let object) = $0, case .string(let elementId)? = object["id"] else { return false }
                return elementId == id
            }), let element = try update(elements[index], at: rest, body) else {
                throw HistoryChangeError(path: Array(path))
            }
            var elements = elements
            elements[index] = element
            return .array(elements)
        default:
            throw HistoryChangeError(path: Array(path))
        }
    }
}

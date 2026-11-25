import Foundation

/// Case-insensitive key-value store preserving insertion order (for predictable CLI / UI output).
public struct FieldMap: Sendable, Equatable, Sequence {
    public struct Entry: Sendable, Equatable {
        public let key: String
        public let value: String
        public init(key: String, value: String) {
            self.key = key
            self.value = value
        }
    }

    public private(set) var entries: [Entry] = []

    public init() {}

    public init(_ pairs: [(String, String)]) {
        for (k, v) in pairs {
            self[k] = v
        }
    }

    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }
    public var values: [String] { entries.map(\.value) }

    public subscript(key: String) -> String? {
        get {
            entries.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame })?.value
        }
        set {
            if let idx = entries.firstIndex(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame }) {
                if let newValue {
                    entries[idx] = Entry(key: entries[idx].key, value: newValue)
                } else {
                    entries.remove(at: idx)
                }
            } else if let newValue {
                entries.append(Entry(key: key, value: newValue))
            }
        }
    }

    public func makeIterator() -> IndexingIterator<[Entry]> {
        entries.makeIterator()
    }
}

public enum LabelMatcher {
    /// Returns the value of the first field whose label contains any of the candidates (case-insensitive), or nil.
    public static func findByAnyContains(_ fields: FieldMap, _ candidates: [String]) -> String? {
        for candidate in candidates {
            for entry in fields {
                if entry.key.range(of: candidate, options: .caseInsensitive) != nil {
                    return entry.value
                }
            }
        }
        return nil
    }

    public static func findByAnyContains(_ fields: FieldMap, _ candidates: String...) -> String? {
        findByAnyContains(fields, candidates)
    }
}

import Foundation

/// Fields a newer version saved that this one does not know (AD-318). A store keeps them beside
/// what it decoded and writes them back, so using an older version for a while loses nothing.
struct NewerFields {
    private var root: [String: Any] = [:]
    /// By the ID of the profile, app rule or vocabulary entry they belong to.
    private var items: [String: [String: Any]] = [:]

    init() {}

    /// `understood` is what this version writes for what it could read of `saved`.
    init(saved: Data, understood: Data) {
        let saved = try? JSONSerialization.jsonObject(with: saved)
        let understood = try? JSONSerialization.jsonObject(with: understood)
        if let saved = saved as? [String: Any], let understood = understood as? [String: Any] {
            root = Self.missing(from: understood, in: saved)
            for key in saved.keys { collect(saved[key], understood[key]) }
        } else {
            collect(saved, understood)
        }
    }

    /// The file to write. A field this version has set meanwhile wins and is not kept any longer.
    mutating func adding(to data: Data) throws -> Data {
        guard !root.isEmpty || !items.isEmpty else { return data }
        var value = try JSONSerialization.jsonObject(with: data)
        if var object = value as? [String: Any] {
            root = Self.missing(from: object, in: root)
            object.merge(root) { current, _ in current }
            for key in object.keys { object[key] = object[key].map { restore($0) } }
            value = object
        } else {
            value = restore(value)
        }
        return try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
    }

    mutating func forget(_ id: UUID) { items[id.uuidString] = nil }

    private mutating func collect(_ saved: Any?, _ understood: Any?) {
        guard let saved = saved as? [Any], let understood = understood as? [Any] else { return }
        let known = Dictionary(understood.compactMap(Self.identified), uniquingKeysWith: { first, _ in first })
        for (id, object) in saved.compactMap(Self.identified) {
            guard let known = known[id] else { continue }
            let missing = Self.missing(from: known, in: object)
            if !missing.isEmpty { items[id] = missing }
        }
    }

    private mutating func restore(_ value: Any) -> Any {
        guard let list = value as? [Any] else { return value }
        return list.map { element in
            guard let (id, object) = Self.identified(element), let kept = items[id] else { return element }
            let missing = Self.missing(from: object, in: kept)
            items[id] = missing
            return object.merging(missing) { current, _ in current }
        }
    }

    private static func missing(from understood: [String: Any], in saved: [String: Any]) -> [String: Any] {
        saved.filter { understood[$0.key] == nil && !($0.value is NSNull) }
    }

    private static func identified(_ value: Any) -> (String, [String: Any])? {
        guard let object = value as? [String: Any], let id = object["id"] as? String else { return nil }
        return (id.uppercased(), object)
    }
}

import Foundation

/// A TDLib object as it comes out of the JSON interface.
typealias TDObject = [String: Any]

extension Dictionary where Key == String, Value == Any {
    var tdType: String { self["@type"] as? String ?? "" }

    func string(_ key: String) -> String { self[key] as? String ?? "" }

    func int(_ key: String) -> Int {
        if let number = self[key] as? NSNumber { return number.intValue }
        if let text = self[key] as? String, let value = Int(text) { return value }
        return 0
    }

    func int64(_ key: String) -> Int64 {
        if let number = self[key] as? NSNumber { return number.int64Value }
        if let text = self[key] as? String, let value = Int64(text) { return value }
        return 0
    }

    func double(_ key: String) -> Double {
        if let number = self[key] as? NSNumber { return number.doubleValue }
        if let text = self[key] as? String, let value = Double(text) { return value }
        return 0
    }

    func bool(_ key: String) -> Bool {
        if let number = self[key] as? NSNumber { return number.boolValue }
        return self[key] as? Bool ?? false
    }

    func object(_ key: String) -> TDObject? { self[key] as? TDObject }

    func objects(_ key: String) -> [TDObject] { self[key] as? [TDObject] ?? [] }

    func int64s(_ key: String) -> [Int64] {
        guard let items = self[key] as? [Any] else { return [] }
        return items.compactMap { item in
            if let number = item as? NSNumber { return number.int64Value }
            if let text = item as? String { return Int64(text) }
            return nil
        }
    }
}

enum JSON {
    static func parse(_ data: Data) -> Any? { try? JSONSerialization.jsonObject(with: data) }

    static func object(_ data: Data) -> TDObject? { parse(data) as? TDObject }

    static func array(_ data: Data) -> [TDObject]? { parse(data) as? [TDObject] }
}

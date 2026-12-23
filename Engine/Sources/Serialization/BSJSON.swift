/// JSON in one consistent style.
///
/// Keys are sorted and the output is indented, so a saved file is easy to read and
/// produces small, clean diffs in Git.

import Foundation

public enum BSJSON {
    /// Encodes a value as readable, stable JSON.
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    /// Decodes a value from JSON.
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }
}

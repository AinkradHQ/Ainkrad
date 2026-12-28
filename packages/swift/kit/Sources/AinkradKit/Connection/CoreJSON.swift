import Foundation
import OpenAPIRuntime

/// Core's times are RFC 3339 UTC, with fractional seconds only when they aren't zero (Rust's
/// `jiff` prints them that way), so reading must accept both forms. The runtime's own ISO 8601
/// transcoder accepts only one.
struct RFC3339: DateTranscoder {
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let whole = Date.ISO8601FormatStyle()

    func encode(_ date: Date) -> String { Self.fractional.format(date) }

    func decode(_ text: String) throws -> Date {
        if let date = try? Self.fractional.parse(text) { return date }
        return try Self.whole.parse(text)
    }
}

/// JSON coders that read and write dates the way Core does, for the bodies this Kit decodes
/// itself rather than through the generated client.
enum CoreJSON {
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            try RFC3339().decode(decoder.singleValueContainer().decode(String.self))
        }
        return decoder
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(RFC3339().encode(date))
        }
        return encoder
    }
}

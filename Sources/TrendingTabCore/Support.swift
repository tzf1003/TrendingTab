import CryptoKit
import Foundation

public extension String {
    var sha256Prefix: String {
        SHA256.hash(data: Data(utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    func trimmedNonEmpty() -> String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// Clip at a character boundary so the result remains valid Unicode, even
    /// when the byte limit falls inside an emoji or a combining sequence.
    func boundedUTF8(_ limit: Int) -> String {
        guard limit > 0 else { return "" }
        guard utf8.count > limit else { return self }
        var end = utf8.index(utf8.startIndex, offsetBy: limit)
        while end > startIndex && end.samePosition(in: self) == nil { end = utf8.index(before: end) }
        return String(self[..<end])
    }
}

public enum TrendingJSON {
    public static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    public static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    public static func data<T: Encodable>(_ value: T) throws -> Data {
        try encoder.encode(value)
    }

    public static func value<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decoder.decode(type, from: data)
    }
}

public enum TrendingPaths {
    public static let appGroup = "group.dev.trendingtab.shared"

    public static func supportDirectory(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return base.appendingPathComponent("TrendingTab", isDirectory: true)
    }

    public static func sharedDirectory(fileManager: FileManager = .default) -> URL {
        if let group = fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroup) {
            return group
        }
        return supportDirectory(fileManager: fileManager)
    }
}

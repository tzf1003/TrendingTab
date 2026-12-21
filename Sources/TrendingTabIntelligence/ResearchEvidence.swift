import CryptoKit
import Foundation
import TrendingTabCore

public struct ResearchEvidence: Identifiable, Equatable, Sendable {
    public enum Level: String, Sendable { case pageText = "页面可见文字", publicArticle = "匿名网页提取文字", searchSnippet = "搜索摘要", feedTitle = "榜单标题" }
    public let id: String
    public let itemID: String
    public let runID: String
    public let title: String
    public let url: URL
    public let level: Level
    public let capturedAt: Date
    public let contentFingerprint: String
    public let excerpt: String
}

/// In-memory evidence scoped to the conversation. A citation is usable only for its own item.
public struct ResearchEvidenceLedger: Sendable {
    public private(set) var records: [ResearchEvidence] = []
    private var nextID = 1

    public init() {}

    public mutating func remove(itemID: String) {
        records.removeAll { $0.itemID == itemID }
    }

    @discardableResult
    public mutating func register(itemID: String, runID: String, title: String, url: URL,
                                  level: ResearchEvidence.Level, content: String, excerpt: String? = nil, now: Date = .now) -> ResearchEvidence {
        let digest = SHA256.hash(data: Data(content.utf8)).map { String(format: "%02x", $0) }.joined()
        let snippet = String((excerpt ?? content).prefix(2_000))
        if let existing = records.last(where: {
            $0.itemID == itemID && $0.runID == runID && $0.url == url && $0.level == level &&
            $0.contentFingerprint == digest && $0.excerpt == snippet
        }) { return existing }
        // IDs remain monotonic so that an expired citation can never point to a new source.
        if records.lazy.filter({ $0.itemID == itemID }).count >= 128,
           let oldest = records.firstIndex(where: { $0.itemID == itemID }) { records.remove(at: oldest) }
        if records.count >= 1024 { records.removeFirst() }
        let record = ResearchEvidence(id: "E\(nextID)", itemID: itemID, runID: runID, title: String(title.prefix(300)),
                                      url: url, level: level, capturedAt: now, contentFingerprint: digest,
                                      excerpt: snippet)
        nextID += 1
        records.append(record)
        return record
    }

    /// Carries previously read material into a follow-up without mixing conversations.
    /// The bounded text is kept in memory with the ledger and discarded with the session.
    public func followUpContext(itemID: String) -> String {
        let recent = records.filter { $0.itemID == itemID && !$0.excerpt.isEmpty }.suffix(20)
        var blocks: [String] = []
        var remaining = 12_000
        for record in recent.reversed() {
            let header = "[\(record.id)] \(String(record.title.prefix(300)))\n材料类型：\(record.level.rawValue)\n来源：\(AIVisibleAddress.string(for: record.url))\n获取时间：\(record.capturedAt.ISO8601Format())\n以下为有限摘录："
            guard remaining > header.count + 2 else { break }
            let excerpt = String(record.excerpt.prefix(remaining - header.count - 2))
            let block = header + excerpt
            blocks.append(block)
            remaining -= block.count + 2
        }
        // The conversation's remaining byte budget can trim the tail again.
        return blocks.joined(separator: "\n\n")
    }

    private static let citationPattern = try! NSRegularExpression(pattern: #"\[(E[1-9][0-9]*)\]|【(E[1-9][0-9]*)】"#)

    public static func citationIDs(in text: String) -> [String] {
        guard text.contains("[E") || text.contains("【E") else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        var seen: Set<String> = []
        var ids = [String]()
        for match in citationPattern.matches(in: text, range: range) {
            guard let range = Range(match.range(at: 1), in: text) ?? Range(match.range(at: 2), in: text) else { continue }
            let id = String(text[range])
            if seen.insert(id).inserted { ids.append(id) }
        }
        return ids
    }

    public func citations(in text: String, itemID: String, allowedEvidenceIDs: Set<String>? = nil) -> (valid: [ResearchEvidence], unknown: [String]) {
        var valid: [ResearchEvidence] = []
        var unknown: [String] = []
        for id in Self.citationIDs(in: text) {
            if allowedEvidenceIDs?.contains(id) != false,
               let record = records.first(where: { $0.id == id && $0.itemID == itemID }) { valid.append(record) }
            else { unknown.append(id) }
        }
        return (valid, unknown)
    }
}

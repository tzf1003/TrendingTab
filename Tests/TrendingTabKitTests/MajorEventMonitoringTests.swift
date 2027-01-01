import Foundation
import GRDB
import XCTest
import TrendingTabAggregation
import TrendingTabCore
@testable import TrendingTabIntelligence
import TrendingTabNetworking
import TrendingTabNotifications
import TrendingTabPersistence
@testable import TrendingTabKit

private actor MonitoringCalls {
    private(set) var prompts: [String] = []
    private let holdFirst: Bool
    private var pending: CheckedContinuation<Void, Never>?
    init(holdFirst: Bool = false) { self.holdFirst = holdFirst }
    func record(_ prompt: String) async {
        prompts.append(prompt)
        if holdFirst && prompts.count == 1 {
            await withCheckedContinuation { pending = $0 }
        }
    }
    func release() { pending?.resume(); pending = nil }
}

private struct MonitoringProvider: AIProvider {
    let connection: AIConnection
    let calls: MonitoringCalls
    var fails = false
    var invalidOutput = false
    var omitDefinitionDecision = false

    func generate(system: String, prompt: String, json: Bool) async throws -> AIResult {
        await calls.record(prompt)
        if fails { throw SourceFailure.unavailable("测试连接失败") }
        if invalidOutput {
            return AIResult(text: "{}", usage: AIUsage(inputTokens: 100, outputTokens: 50, estimated: false), finishReason: "stop")
        }
        let ids = prompt.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix("- ") }.compactMap {
            String($0.dropFirst(2)).components(separatedBy: ": [").first
        }
        var payload: [String: Any] = ["importance": 90, "confidence": 0.95, "category": "科技",
            "summary": "多来源报道了卫星发射", "reason": "公开报道", "evidenceIDs": ids, "matchedTopicIDs": [],
            "matchesDefinition": !prompt.contains("仅限交通中断")]
        if omitDefinitionDecision { payload.removeValue(forKey: "matchesDefinition") }
        let text = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
        return AIResult(text: "```json\n\(text)\n```", usage: AIUsage(inputTokens: 100, outputTokens: 50, estimated: false), finishReason: "stop")
    }

    func stream(system: String, prompt: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

private struct NoMonitoringNetwork: HTTPTransport {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse { throw SourceFailure.unavailable("测试禁止联网") }
}

@MainActor
final class MajorEventMonitoringTests: XCTestCase {
    private func stored(_ source: String, _ id: String, _ title: String, now: Date = .now) -> StoredItem {
        StoredItem(item: NormalizedItem(sourceID: source, boardID: "\(source).hot", nativeID: id, title: title,
            url: URL(string: "https://example.com/\(source)/\(id)")!, rank: 1), firstSeenAt: now, lastSeenAt: now,
            previousRank: nil, contentHash: title.sha256Prefix, historical: false)
    }

    func testChineseReportsWithDifferentWordingFormOneMultiSourceEvent() throws {
        let reports = [stored("weibo", "1", "中国成功发射新一代卫星"), stored("baidu", "2", "我国成功发射新一代卫星")]
        let groups = EventGrouper.group(reports, now: .now)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.independentSourceCount, 2)
        XCTAssertEqual(Set(try XCTUnwrap(groups.first).itemIDs), Set(reports.map(\.id)))
        XCTAssertEqual(groups.map(\.materialFingerprint), EventGrouper.group(reports.reversed(), now: .now).map(\.materialFingerprint))
    }

    func testPersonnelResignationReportsWithDifferentPhrasingFormOneEvent() throws {
        let reports = [
            stored("weibo", "1", "黄仁勋宣布辞去董事长职务"),
            stored("baidu", "2", "黄仁勋辞职获批，将卸任公司董事长"),
        ]

        let groups = EventGrouper.group(reports, now: .now)

        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(Set(try XCTUnwrap(groups.first).itemIDs), Set(reports.map(\.id)))
        XCTAssertTrue(EventGrouper.isPersonnelChange(reports[0].item.title))
        XCTAssertTrue(EventGrouper.isPersonnelChange(reports[1].item.title))
    }

    func testPersonnelChangesForDifferentPeopleStaySeparate() {
        let reports = [
            stored("weibo", "1", "张三辞去公司董事长职务"),
            stored("baidu", "2", "李四宣布辞去公司董事长职务"),
        ]

        XCTAssertEqual(EventGrouper.group(reports, now: .now).count, 2)
    }

    func testShortSharedFragmentsAndDifferentEventNumbersStaySeparate() {
        let reports = [stored("weibo", "1", "四川发生6级地震"), stored("baidu", "2", "四川发生3级地震"),
            stored("news", "3", "北京今日天气晴朗"), stored("news", "4", "上海今日天气阴雨")]
        XCTAssertEqual(EventGrouper.group(reports, now: .now).count, 4)
    }

    func testFencedModelJSONRetainsFieldAndEvidenceValidation() throws {
        let valid = "{\"importance\":80,\"confidence\":0.9,\"summary\":\"摘要\",\"evidenceIDs\":[\"weibo:1\"]}"
        XCTAssertEqual(try AssessmentParser.parse("```json\n\(valid)\n```", allowedEvidence: ["weibo:1"], allowedTopics: []).importance, 80)
        XCTAssertThrowsError(try AssessmentParser.parse(valid, allowedEvidence: ["weibo:1"], allowedTopics: [], requireDefinitionMatch: true))
        for invalid in ["1", "null", "\"true\""] {
            let malformed = "{\"matchesDefinition\":\(invalid)," + valid.dropFirst()
            XCTAssertThrowsError(try AssessmentParser.parse(malformed, allowedEvidence: ["weibo:1"], allowedTopics: [], requireDefinitionMatch: true))
        }
        XCTAssertThrowsError(try AssessmentParser.parse("```json\n\(valid)\n```", allowedEvidence: ["other"], allowedTopics: []))
        XCTAssertThrowsError(try AssessmentParser.parse("说明\n\(valid)", allowedEvidence: ["weibo:1"], allowedTopics: []))
        XCTAssertThrowsError(try AssessmentParser.parse(valid.replacingOccurrences(of: "0.9", with: "90"), allowedEvidence: ["weibo:1"], allowedTopics: []))
        XCTAssertEqual(try EventSummaryParser.parse("```json\n{\"summary\":\"摘要\",\"evidenceIDs\":[\"weibo:1\"]}\n```", allowedEvidence: ["weibo:1"]), "摘要")
        let batch = try SemanticTopicBatch(description: "卫星", items: [stored("weibo", "1", "卫星发射")])
        XCTAssertEqual(try batch.parse("```json\n{\"matchedIDs\":[\"weibo:1\"]}\n```"), ["weibo:1"])
    }

    func testIndependentEvidenceMatchesDistinctLinksAndSourcesRegardlessOfOrder() throws {
        func report(_ platform: String, _ article: String) -> StoredItem {
            var record = stored(platform, article, "今日正式开通跨海大桥")
            record.item.url = URL(string: "https://example.com/\(article)?utm_source=\(platform)")!
            return record
        }
        let shared = [report("A", "x"), report("B", "x")]
        XCTAssertEqual(MajorEventEligibility.independentSourceCount(shared), 1)
        XCTAssertEqual(EventGrouper.group(shared, now: .now).first?.independentSourceCount, 1)
        let mixed = shared + [report("A", "y")]
        XCTAssertEqual(MajorEventEligibility.independentSourceCount(mixed), 2)
        XCTAssertEqual(MajorEventEligibility.independentSourceCount(mixed.reversed()), 2)
        let crossed = shared + [report("C", "y"), report("C", "z")]
        XCTAssertEqual(MajorEventEligibility.independentSourceCount(crossed), 2)
        let group = try XCTUnwrap(EventGrouper.group(crossed, now: .now).first)
        XCTAssertEqual(group.independentSourceCount, 2)
        var assessed = group
        assessed.importance = 100
        assessed.confidence = 1
        assessed.assessmentSourceIDs = ["A", "B"]
        assessed.assessmentIndependentSourceCount = 1
        XCTAssertFalse(MajorEventEligibility.qualifies(assessed, filter: TabFilter(authoritativeSourceIDs: ["C"])))
        XCTAssertTrue(MajorEventEligibility.qualifies(assessed, filter: TabFilter(authoritativeSourceIDs: ["B"])))
    }

    func testEditingMajorEventRulesReusesScoresButReclassifiesDefinitionAndPersistsDecision() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try AppDatabase(path: directory.appendingPathComponent("test.sqlite").path)
        let article = stored("weibo", "1", "中国成功发射新一代卫星")
        try database.save(result: FetchResult(sourceID: "weibo", boardID: "weibo.hot",
            fetchedAt: article.lastSeenAt, parserVersion: "fixture", items: [article.item]))
        let connection = AIConnection(name: "测试", kind: .openAIChat, baseURL: URL(string: "https://example.com/v1")!,
                                      model: "test", credentialAccount: "fixture")
        var assignment = AIAssignment.empty
        assignment.classification = connection.id
        try database.saveDocument([connection], key: "connections")
        try database.saveDocument(assignment, key: "assignment")
        var tab = TabDefinition(title: "重大事件", kind: .majorEvents, sort: .importance, monitoringEnabled: true)
        tab.notification.enabled = true
        try database.saveDocument([tab], key: "tabs")
        let calls = MonitoringCalls()
        func makeModel() -> TrendingAppModel {
            TrendingAppModel(database: database, transport: NoMonitoringNetwork(), snapshotDirectory: directory,
                automaticCredential: { _ in "fixture" }, automaticProvider: { connection, _ in MonitoringProvider(connection: connection, calls: calls) })
        }
        let model = makeModel()
        defer { model.stop() }
        func waitForAssessment() async throws {
            for _ in 0..<200 {
                if model.events.first?.assessedAt != nil && !model.analyzingMajorEvents { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTFail("Expected an assessment to be published")
        }
        var settings = model.settings
        settings.aiEnabled = true
        model.updateSettings(settings)
        try await waitForAssessment()
        XCTAssertEqual(model.events.first?.status, "candidate")
        var rule = model.majorEventFilter
        rule.authoritativeSourceIDs = ["weibo"]
        try model.updateMajorEventRules(rule)
        XCTAssertEqual(model.events.first?.status, "major")
        XCTAssertEqual(model.snapshot?.tabs.first?.rows.count, 1)
        XCTAssertEqual(AlertPolicy.candidates(events: model.events, tabs: model.tabs, now: .now).count, 1)
        rule.minimumImportance = 91
        try model.updateMajorEventRules(rule)
        XCTAssertEqual(model.snapshot?.tabs.first?.rows.count, 0)
        XCTAssertTrue(AlertPolicy.candidates(events: model.events, tabs: model.tabs, now: .now).isEmpty)
        rule.minimumImportance = 90
        rule.minimumConfidence = 0.96
        try model.updateMajorEventRules(rule)
        XCTAssertEqual(model.events.first?.status, "candidate")
        rule.minimumConfidence = 0.95
        rule.minimumIndependentSources = 1
        rule.authoritativeSourceIDs = []
        try model.updateMajorEventRules(rule)
        XCTAssertEqual(model.events.first?.status, "major")
        let before = await calls.prompts
        XCTAssertEqual(before.count, 1)
        rule.semanticPrompt = "仅限交通中断"
        try model.updateMajorEventRules(rule)
        XCTAssertEqual(model.events.first?.status, "pending-analysis")
        XCTAssertNil(model.events.first?.brief)
        try await waitForAssessment()
        let prompts = await calls.prompts
        XCTAssertEqual(prompts.count, 2)
        XCTAssertTrue(try XCTUnwrap(prompts.last).contains("仅限交通中断"))
        XCTAssertFalse(try XCTUnwrap(prompts.last).contains("重要人物、政府领导人"))
        XCTAssertEqual(model.events.first?.status, "candidate")
        let event = try XCTUnwrap(model.events.first)
        XCTAssertEqual(model.eventDiagnostics[event.id]?.stage, "outside-definition")
        let restored = makeModel()
        defer { restored.stop() }
        XCTAssertEqual(restored.majorEventFilter, rule)
        XCTAssertEqual(restored.events.first?.status, "candidate")
        XCTAssertEqual(restored.tabs.first?.id, tab.id)
        XCTAssertEqual(restored.tabs.first?.notification, tab.notification)
        rule.semanticPrompt = "包括航天新进展"
        try restored.updateMajorEventRules(rule)
        for _ in 0..<200 where restored.events.first?.status != "major" { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(restored.events.first?.status, "major")
        XCTAssertEqual(restored.snapshot?.tabs.first?.rows.count, 1)
    }

    func testLateAssessmentCannotOverwriteNewDefinitionOrPublishAnAlert() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try AppDatabase(path: directory.appendingPathComponent("test.sqlite").path)
        let article = stored("weibo", "1", "中国成功发射新一代卫星")
        try database.save(result: FetchResult(sourceID: "weibo", boardID: "weibo.hot",
            fetchedAt: article.lastSeenAt, parserVersion: "fixture", items: [article.item]))
        let connection = AIConnection(name: "测试", kind: .openAIChat, baseURL: URL(string: "https://example.com/v1")!,
                                      model: "test", credentialAccount: "fixture")
        var assignment = AIAssignment.empty
        assignment.classification = connection.id
        try database.saveDocument([connection], key: "connections")
        try database.saveDocument(assignment, key: "assignment")
        var tab = TabDefinition(title: "重大事件", kind: .majorEvents, sort: .importance, monitoringEnabled: true)
        tab.notification.enabled = true
        tab.filter.minimumIndependentSources = 1
        try database.saveDocument([tab], key: "tabs")
        let calls = MonitoringCalls(holdFirst: true)
        let model = TrendingAppModel(database: database, transport: NoMonitoringNetwork(), snapshotDirectory: directory,
            automaticCredential: { _ in "fixture" }, automaticProvider: { connection, _ in MonitoringProvider(connection: connection, calls: calls) })
        defer { model.stop(); Task { await calls.release() } }
        var settings = model.settings
        settings.aiEnabled = true
        model.updateSettings(settings)
        for _ in 0..<200 where await calls.prompts.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let initial = await calls.prompts
        XCTAssertEqual(initial.count, 1)
        var rule = model.majorEventFilter
        rule.semanticPrompt = "仅限交通中断"
        try model.updateMajorEventRules(rule)
        for _ in 0..<200 where model.events.first?.matchesDefinition == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.events.first?.matchesDefinition, false)
        await calls.release()
        var states: [String] = []
        for _ in 0..<200 {
            states = try await database.writer.read { try String.fetchAll($0, sql: "SELECT state FROM ai_runs ORDER BY state") }
            if states.contains("discarded") { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(states, ["completed", "discarded"])
        XCTAssertEqual(model.events.first?.assessmentDefinitionID, rule.majorEventDefinitionID)
        XCTAssertEqual(model.events.first?.status, "candidate")
        XCTAssertTrue(model.snapshot?.tabs.first?.rows.isEmpty == true)
        XCTAssertTrue(AlertPolicy.candidates(events: model.events, tabs: model.tabs, now: .now).isEmpty)
    }

    func testInvalidRulesDoNotReplaceSavedCriteria() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try AppDatabase(path: directory.appendingPathComponent("test.sqlite").path)
        let model = TrendingAppModel(database: database, transport: NoMonitoringNetwork(), snapshotDirectory: directory,
                                     automaticCredential: { _ in nil }, automaticProvider: nil)
        defer { model.stop() }
        let original = model.tabs
        XCTAssertThrowsError(try model.updateMajorEventRules(TabFilter(minimumConfidence: 1.1)))
        XCTAssertThrowsError(try model.updateMajorEventRules(TabFilter(minimumIndependentSources: 9)))
        XCTAssertThrowsError(try model.updateMajorEventRules(TabFilter(minimumImportance: -1)))
        XCTAssertThrowsError(try model.updateMajorEventRules(TabFilter(semanticPrompt: String(repeating: "文", count: 2001))))
        XCTAssertThrowsError(try model.updateMajorEventRules(TabFilter(semanticPrompt: "  \n")))
        XCTAssertEqual(model.tabs, original)
        XCTAssertEqual(try database.document([TabDefinition].self, key: "tabs"), original)
    }

    func testFailedRuleWriteLeavesStoredAndDisplayedCriteriaIntact() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try AppDatabase(path: directory.appendingPathComponent("test.sqlite").path)
        let report = stored("news", "1", "大桥通车")
        try database.save(result: FetchResult(sourceID: report.item.sourceID, boardID: report.item.boardID,
                                              fetchedAt: .now, parserVersion: "fixture", items: [report.item]))
        let model = TrendingAppModel(database: database, transport: NoMonitoringNetwork(), snapshotDirectory: directory,
                                     automaticCredential: { _ in nil }, automaticProvider: nil)
        defer { model.stop() }
        let original = model.tabs
        let events = try database.events()
        XCTAssertFalse(events.isEmpty)
        try database.writer.write { db in
            try db.execute(sql: "CREATE TRIGGER fail_write BEFORE DELETE ON events BEGIN SELECT RAISE(ABORT, 'test'); END")
        }
        XCTAssertThrowsError(try model.updateMajorEventRules(TabFilter(semanticPrompt: "交通事件")))
        XCTAssertEqual(model.tabs, original)
        XCTAssertEqual(try database.document([TabDefinition].self, key: "tabs"), original)
        XCTAssertEqual(try database.events(), events)
    }

    func testMonitoringPrioritizesMultiSourceEvidenceAndPublishesFencedAssessment() async throws {
        try await exerciseMonitoring(fails: false)
    }

    func testFailedClassificationStopsThePassAndExplainsTheFailure() async throws {
        try await exerciseMonitoring(fails: true)
    }

    func testInvalidAssessmentContinuesToOtherCandidatesAndAccountsForReturnedUsage() async throws {
        try await exerciseMonitoring(fails: false, invalidOutput: true)
    }

    func testDefaultDefinitionAlsoRequiresAnExplicitDecisionForNewAssessments() async throws {
        try await exerciseMonitoring(fails: false, omitDefinitionDecision: true)
    }

    func testEventSessionUsesLinkedReportsAsEvidence() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try AppDatabase(path: directory.appendingPathComponent("test.sqlite").path)
        let now = Date()
        let reports = [
            stored("weibo", "1", "黄仁勋宣布辞去董事长职务", now: now),
            stored("baidu", "2", "黄仁勋辞职获批，将卸任公司董事长", now: now),
            stored("news", "3", "黄仁勋离任后继任安排待公布", now: now),
        ]
        for report in reports {
            try database.save(result: FetchResult(sourceID: report.item.sourceID, boardID: report.item.boardID,
                fetchedAt: report.lastSeenAt, parserVersion: "fixture", items: [report.item]))
        }
        let event = EventCluster(title: "黄仁勋辞职", itemIDs: reports.map(\.id), independentSourceCount: 3,
                                 brief: EventBrief(overview: "已确认离任", importanceAnalysis: "影响公司治理",
                                                   openQuestions: ["新任负责人何时到岗？"]),
                                 assessmentSourceIDs: reports.map { $0.item.sourceID },
                                 materialFingerprint: try XCTUnwrap(EventGrouper.group(database.recentItems(since: .distantPast), now: now).first).materialFingerprint,
                                 updatedAt: now, createdAt: now)
        try database.save(events: [event])
        let model = TrendingAppModel(database: database, transport: NoMonitoringNetwork(), snapshotDirectory: directory,
                                     automaticCredential: { _ in nil }, automaticProvider: nil)
        defer { model.stop() }

        let evidence = model.analysisEvidence(for: "event:\(event.id.uuidString)")

        XCTAssertTrue(evidence.contains("已确认离任"))
        XCTAssertTrue(evidence.contains("影响公司治理"))
        XCTAssertTrue(evidence.contains("新任负责人何时到岗？"))
        XCTAssertTrue(evidence.contains("最近采集"))
        XCTAssertFalse(model.analysisEvidence(for: reports[1].id).contains("已确认离任"))
        XCTAssertEqual(model.analysisStoryURL(for: reports[1].id, preferred: reports[0].item.url), reports[1].item.url)
        XCTAssertEqual(model.analysisStoryURL(for: "event:\(event.id.uuidString)", preferred: reports[2].item.url), reports[2].item.url)
        XCTAssertNotEqual(model.analysisStoryURL(for: "event:\(event.id.uuidString)", preferred: URL(string: "https://elsewhere.example/")),
                          URL(string: "https://elsewhere.example/"))
        for report in reports {
            XCTAssertTrue(evidence.contains(report.item.title))
            XCTAssertTrue(evidence.contains("来源：\(report.item.sourceID)"))
        }
    }

    func testSplitEventKeepsOneIdentityAndPersistsBothGroups() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try AppDatabase(path: directory.appendingPathComponent("test.sqlite").path)
        let now = Date()
        let original = stored("toutiao", "1", "新一代卫星成功发射", now: now.addingTimeInterval(-10))
        let changed = stored("baidu", "2", "音乐节开幕", now: now)
        for report in [original, changed] {
            try database.save(result: FetchResult(sourceID: report.item.sourceID, boardID: report.item.boardID,
                fetchedAt: report.lastSeenAt, parserVersion: "fixture", items: [report.item]))
        }
        let previous = EventCluster(title: original.item.title, itemIDs: [original.id, changed.id], independentSourceCount: 2,
                                    materialFingerprint: "previous", updatedAt: now, createdAt: now.addingTimeInterval(-60))
        try database.save(events: [previous])
        let model = TrendingAppModel(database: database, transport: NoMonitoringNetwork(), snapshotDirectory: directory,
                                     automaticCredential: { _ in nil }, automaticProvider: nil)
        defer { model.stop() }

        XCTAssertEqual(model.events.count, 2)
        XCTAssertEqual(model.events.first { $0.itemIDs == [original.id] }?.id, previous.id)
        let other = try XCTUnwrap(model.events.first { $0.itemIDs == [changed.id] })
        XCTAssertNotEqual(other.id, previous.id)
        XCTAssertEqual(other.status, "pending-analysis")
        XCTAssertEqual(try database.events().count, 2)
        try database.save(events: model.events)
        let restored = TrendingAppModel(database: database, transport: NoMonitoringNetwork(), snapshotDirectory: directory,
                                        automaticCredential: { _ in nil }, automaticProvider: nil)
        defer { restored.stop() }
        XCTAssertEqual(restored.events.first { $0.itemIDs == [changed.id] }?.id, other.id)
        XCTAssertEqual(restored.events.first { $0.itemIDs == [original.id] }?.id, previous.id)
    }

    func testSplitDuringMergePrefersMostSharedReportsAndKeepsLiveLinks() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try AppDatabase(path: directory.appendingPathComponent("test.sqlite").path)
        let now = Date()
        let first = stored("weibo", "1", "音乐节开幕", now: now)
        let second = stored("toutiao", "2", "卫星发射成功", now: now)
        let third = stored("news", "3", "卫星发射成功", now: now)
        let fourth = stored("baidu", "4", "音乐节开幕", now: now)
        for report in [first, second, third, fourth] {
            try database.save(result: FetchResult(sourceID: report.item.sourceID, boardID: report.item.boardID,
                fetchedAt: now, parserVersion: "fixture", items: [report.item]))
        }
        let previous = EventCluster(title: first.item.title, itemIDs: [first.id, second.id, third.id], independentSourceCount: 3,
                                    materialFingerprint: "previous", updatedAt: now, createdAt: now.addingTimeInterval(-60))
        let separate = EventCluster(title: fourth.item.title, itemIDs: [fourth.id], independentSourceCount: 1,
                                    materialFingerprint: "separate", updatedAt: now, createdAt: now)
        try database.save(events: [previous, separate])
        // A failed refresh can leave a redirect saved ahead of the event snapshot.
        try database.saveDocument([separate.id: EventIDRedirect(targetID: previous.id, updatedAt: now)], key: "eventIDRedirects")

        let model = TrendingAppModel(database: database, transport: NoMonitoringNetwork(), snapshotDirectory: directory,
                                     automaticCredential: { _ in nil }, automaticProvider: nil)
        defer { model.stop() }
        XCTAssertEqual(model.events.first { $0.itemIDs.contains(second.id) }?.id, previous.id)
        XCTAssertEqual(model.events.first { $0.itemIDs.contains(first.id) }?.id, separate.id)
        model.reveal(eventID: separate.id)
        XCTAssertEqual(model.requestedEventID, separate.id)
        let redirects = try database.document([UUID: EventIDRedirect].self, key: "eventIDRedirects")
        XCTAssertNil(redirects?[separate.id])
    }

    func testMergedEventsKeepOldEventLinksResolvable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try AppDatabase(path: directory.appendingPathComponent("test.sqlite").path)
        let now = Date()
        let reports = [
            stored("weibo", "1", "黄仁勋宣布辞去董事长职务", now: now),
            stored("baidu", "2", "黄仁勋辞职获批，将卸任公司董事长", now: now),
        ]
        for report in reports {
            try database.save(result: FetchResult(sourceID: report.item.sourceID, boardID: report.item.boardID,
                fetchedAt: report.lastSeenAt, parserVersion: "fixture", items: [report.item]))
        }
        let earliest = EventCluster(title: reports[0].item.title, itemIDs: [reports[0].id], independentSourceCount: 1,
                                    materialFingerprint: "first", updatedAt: now.addingTimeInterval(-60), createdAt: now.addingTimeInterval(-120))
        let later = EventCluster(title: reports[1].item.title, itemIDs: [reports[1].id], independentSourceCount: 1,
                                 materialFingerprint: "second", updatedAt: now, createdAt: now.addingTimeInterval(-30))
        try database.save(events: [earliest, later])

        let obsolete = UUID(), orphaned = UUID(), active = UUID()
        try database.saveDocument([
            obsolete: EventIDRedirect(targetID: earliest.id, updatedAt: now.addingTimeInterval(-8 * 86_400)),
            orphaned: EventIDRedirect(targetID: UUID(), updatedAt: now),
            active: EventIDRedirect(targetID: later.id, updatedAt: now.addingTimeInterval(-60))
        ], key: "eventIDRedirects")

        let model = TrendingAppModel(database: database, transport: NoMonitoringNetwork(), snapshotDirectory: directory,
                                     automaticCredential: { _ in nil }, automaticProvider: nil)
        XCTAssertEqual(try XCTUnwrap(model.events.first).id, earliest.id)
        model.reveal(eventID: later.id)
        XCTAssertEqual(model.requestedEventID, earliest.id)
        model.stop()

        let restored = TrendingAppModel(database: database, transport: NoMonitoringNetwork(), snapshotDirectory: directory,
                                        automaticCredential: { _ in nil }, automaticProvider: nil)
        defer { restored.stop() }
        restored.reveal(eventID: later.id)
        XCTAssertEqual(restored.requestedEventID, earliest.id)
        restored.reveal(eventID: active)
        XCTAssertEqual(restored.requestedEventID, earliest.id)
        let redirects = try XCTUnwrap(database.document([UUID: EventIDRedirect].self, key: "eventIDRedirects"))
        XCTAssertEqual(Set(redirects.keys), [later.id, active])
        XCTAssertLessThan(try XCTUnwrap(redirects[active]?.updatedAt), now.addingTimeInterval(-30))
    }

    private func exerciseMonitoring(fails: Bool, invalidOutput missingFields: Bool = false, omitDefinitionDecision: Bool = false) async throws {
        let invalidOutput = missingFields || omitDefinitionDecision
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try AppDatabase(path: directory.appendingPathComponent("test.sqlite").path)
        let connection = AIConnection(name: "测试", kind: .openAIChat, baseURL: URL(string: "https://example.com/v1")!, model: "test", credentialAccount: "fixture")
        let tab = TabDefinition(title: "重大事件", kind: .majorEvents, sort: .importance)
        var assignment = AIAssignment.empty
        assignment.classification = connection.id
        try database.saveDocument([connection], key: "connections")
        try database.saveDocument(assignment, key: "assignment")
        try database.saveDocument([tab], key: "tabs")
        let now = Date()
        let reports = [stored("weibo", "1", "中国成功发射新一代卫星", now: now.addingTimeInterval(-60)),
            stored("baidu", "2", "我国成功发射新一代卫星", now: now.addingTimeInterval(-60)),
            stored("zhihu", "3", "音乐综艺开播", now: now)]
        for report in reports {
            try database.save(result: FetchResult(sourceID: report.item.sourceID, boardID: report.item.boardID,
                fetchedAt: report.lastSeenAt, parserVersion: "fixture", items: [report.item]))
        }
        let calls = MonitoringCalls()
        let model = TrendingAppModel(database: database, transport: NoMonitoringNetwork(), snapshotDirectory: directory,
            automaticCredential: { _ in "fixture" }, automaticProvider: { connection, _ in
                MonitoringProvider(connection: connection, calls: calls, fails: fails, invalidOutput: missingFields,
                                   omitDefinitionDecision: omitDefinitionDecision)
            })
        defer { model.stop() }
        XCTAssertTrue(try XCTUnwrap(model.majorEventAnalysisCoverage).contains("开启 AI 分析"))
        var settings = model.settings
        settings.aiEnabled = true
        settings.dailyRequestLimit = fails || invalidOutput ? 100 : 1
        model.updateSettings(settings)
        for _ in 0..<200 {
            if !model.analyzingMajorEvents && (model.majorEventAnalysisIssue != nil ||
                (invalidOutput && model.eventDiagnostics.values.filter { $0.stage == "failed" }.count == 2)) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let prompts = await calls.prompts
        XCTAssertEqual(prompts.count, invalidOutput ? 2 : 1)
        XCTAssertTrue(try XCTUnwrap(prompts.first).contains("weibo:1"))
        XCTAssertTrue(try XCTUnwrap(prompts.first).contains("baidu:2"))
        XCTAssertFalse(try XCTUnwrap(prompts.first).contains("zhihu:3"))
        XCTAssertTrue(try XCTUnwrap(prompts.first).contains("发布时间："))
        XCTAssertTrue(try XCTUnwrap(prompts.first).contains("发布时间：未知"))
        XCTAssertTrue(try XCTUnwrap(prompts.first).contains("首次采集时间："))
        XCTAssertTrue(try XCTUnwrap(prompts.first).contains("已有摘要："))
        XCTAssertTrue(try XCTUnwrap(prompts.first).contains("重要人物、政府领导人或重要组织负责人"))
        let states = try await database.writer.read { try String.fetchAll($0, sql: "SELECT state FROM ai_runs") }
        if fails || invalidOutput {
            XCTAssertEqual(states, Array(repeating: invalidOutput ? "failed-accounted" : "unknown-accounted", count: invalidOutput ? 2 : 1))
            XCTAssertEqual(model.events.filter { $0.status == "major" }.count, 0)
            let reason = omitDefinitionDecision ? "是否符合重大事件定义" : (invalidOutput ? "模型输出缺少必要字段" : "测试连接失败")
            XCTAssertTrue(try XCTUnwrap(model.majorEventAnalysisCoverage).contains(reason))
            if invalidOutput {
                XCTAssertNil(model.majorEventAnalysisIssue)
                XCTAssertEqual(model.eventDiagnostics.values.filter { $0.stage == "failed" }.count, 2)
            } else {
                XCTAssertEqual(model.diagnostics.first { $0.id == "event-analysis" }?.state, "failed")
            }
            if invalidOutput {
                let tokens = try await database.writer.read { try Int.fetchOne($0, sql: "SELECT reserved_tokens FROM ai_runs") }
                XCTAssertEqual(tokens, 150)
            }
        } else {
            XCTAssertEqual(states, ["completed"])
            XCTAssertEqual(model.events.filter { $0.status == "major" }.count, 1)
            XCTAssertEqual(model.snapshot?.tabs.first?.rows.count, 1)
            XCTAssertEqual(model.events.first { $0.status == "major" }?.assessmentSourceIDs, ["baidu", "weibo"])
            XCTAssertEqual(model.events.first { $0.status == "major" }?.assessmentReason, "公开报道")
            XCTAssertEqual(model.events.first { $0.status == "major" }?.assessmentEvidenceIDs, ["baidu:2", "weibo:1"])
            XCTAssertEqual(model.events.first { $0.status == "major" }?.assessmentVersion, 3)
            XCTAssertNotNil(model.events.first { $0.status == "major" }?.assessedAt)
            XCTAssertEqual(model.events.first { $0.status == "major" }?.brief?.importanceAnalysis, "公开报道")
            let event = try XCTUnwrap(model.events.first { $0.status == "major" })
            let diagnostic = try XCTUnwrap(model.eventDiagnostics[event.id])
            XCTAssertEqual(diagnostic.stage, "published")
            XCTAssertEqual(diagnostic.materialIDs, ["baidu:2", "weibo:1"])
            XCTAssertEqual(diagnostic.sourceIDs, ["baidu", "weibo"])
            XCTAssertEqual(diagnostic.evidenceIDs, ["baidu:2", "weibo:1"])
            XCTAssertEqual(diagnostic.assessmentVersion, 3)
            XCTAssertTrue(try XCTUnwrap(model.snapshot?.tabs.first?.coverage).contains("预算不足"))
        }
    }

    func testExpiredEventDiagnosticsArePrunedWhileKeepingActiveFailures() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try AppDatabase(path: directory.appendingPathComponent("test.sqlite").path)
        let now = Date()
        let report = stored("weibo", "1", "活跃事件报道", now: now)
        try database.save(result: FetchResult(sourceID: report.item.sourceID, boardID: report.item.boardID,
                                              fetchedAt: report.lastSeenAt, parserVersion: "fixture", items: [report.item]))
        let activeEvent = EventCluster(title: report.item.title, itemIDs: [report.id], independentSourceCount: 1,
                                       groupingReason: "单条报道", status: "pending-analysis",
                                       materialFingerprint: report.id.sha256Prefix, updatedAt: now, createdAt: now)
        try database.save(events: [activeEvent])

        let staleID = UUID()
        let staleDiagnostic = EventDiagnostic(
            id: staleID, stage: "pending-analysis", message: "过期事件",
            materialIDs: ["weibo:expired"], sourceIDs: ["weibo"], updatedAt: now.addingTimeInterval(-60)
        )
        let activeFailure = EventDiagnostic(
            id: activeEvent.id, stage: "failed", message: "模型输出缺少必要字段",
            materialIDs: [report.id], sourceIDs: ["weibo"], updatedAt: now.addingTimeInterval(-30)
        )
        try database.saveDocument([staleID: staleDiagnostic, activeEvent.id: activeFailure], key: "eventDiagnostics")

        let model = TrendingAppModel(database: database, transport: NoMonitoringNetwork(), snapshotDirectory: directory,
                                     automaticCredential: { _ in nil }, automaticProvider: nil)
        defer { model.stop() }

        XCTAssertNil(model.eventDiagnostics[staleID], "Expired event diagnostics must not be retained")
        XCTAssertEqual(Set(model.eventDiagnostics.keys), Set(model.events.map(\.id)))
        XCTAssertEqual(model.eventDiagnostics[activeEvent.id]?.stage, "failed")
        let persisted = try XCTUnwrap(database.document([UUID: EventDiagnostic].self, key: "eventDiagnostics"))
        XCTAssertNil(persisted[staleID])
        XCTAssertEqual(Set(persisted.keys), Set(model.events.map(\.id)))
    }
}

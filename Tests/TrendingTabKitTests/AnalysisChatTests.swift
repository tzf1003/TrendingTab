import Foundation
import XCTest
import TrendingTabCore
import TrendingTabIntelligence
import TrendingTabKit
import TrendingTabNetworking

@MainActor
private final class EvidenceSnapshotFixture {
    var ids: Set<String> = []
}

final class AnalysisChatTests: XCTestCase {
    @MainActor
    func testOverLimitDraftCannotRetryAPreviousQuestion() async throws {
        let fixture = ChatFixture([.init(Self.chat("原问题的回答"))])
        let model = AnalysisChatModel(session: fixture.session)
        let connection = Self.connection(.openAIChat, fixture)
        model.send("原问题", itemID: "a", evidence: "", connection: connection, credential: "fixture")
        try await waitUntil { !model.session(for: "a").isStreaming }
        let long = String(repeating: "长", count: AnalysisChatModel.maximumQuestionBytes / 3 + 1)
        model.send(long, itemID: "a", evidence: "", connection: connection, credential: "fixture")
        XCTAssertNotNil(model.session(for: "a").error)
        model.retry(itemID: "a", evidence: "", connection: connection, credential: "fixture")
        XCTAssertFalse(model.session(for: "a").isStreaming)
        XCTAssertEqual(model.session(for: "a").messages.last?.text, "原问题的回答")
        XCTAssertEqual(fixture.requests.count, 1)
    }

    @MainActor
    func testQuestionTooLargeForModelDoesNotConsumeAnAttachment() async throws {
        let fixture = ChatFixture([])
        let model = AnalysisChatModel(session: fixture.session)
        var connection = Self.connection(.openAIChat, fixture)
        connection.contextWindow = 4_096
        var loaded = false
        let question = String(repeating: "问题", count: 900)
        model.send(question, itemID: "a", evidence: "标题", connection: connection, credential: "fixture",
                   pageLoader: { loaded = true; return .init(text: "网页") })
        try await waitUntil { !model.session(for: "a").isStreaming }
        XCTAssertFalse(loaded)
        XCTAssertTrue(fixture.requests.isEmpty)
        XCTAssertEqual(model.session(for: "a").messages.first?.text, question)
        XCTAssertNotNil(model.session(for: "a").error)
    }

    @MainActor
    func testClippedEvidenceCannotBeCitedAndLatestPairSurvivesLargePage() async throws {
        let fixture = ChatFixture([.init(Self.chat("最新的回答")), .init(Self.chat("正文依据 [E1]"))])
        let model = AnalysisChatModel(session: fixture.session)
        var connection = Self.connection(.openAIChat, fixture)
        connection.contextWindow = 4_096
        model.send("之前的问题", itemID: "story", evidence: "", connection: connection, credential: "fixture")
        try await waitUntil { !model.session(for: "story").isStreaming }
        let large = String(repeating: "长文🗞️", count: 2_000)
        model.send("请继续", itemID: "story", evidence: "当前标题" + large, connection: connection, credential: "fixture",
                   researchContext: "[E2] 近期证据 " + large + " [E3] 已超长",
                   pageLoader: { .init(text: "[E1] 可见正文 " + large, coverage: .readable(large.count)) },
                   evidenceSnapshot: { ["E1", "E2", "E3"] })
        try await waitUntil { !model.session(for: "story").isStreaming }
        let session = model.session(for: "story")
        let history = try Self.history(XCTUnwrap(fixture.requests.last))
        XCTAssertTrue(session.contextShortened)
        XCTAssertNil(session.messages.first?.initialPage)
        XCTAssertEqual(session.messages.dropLast().last?.initialPage, .excerpt(nil))
        XCTAssertTrue(history.contains { $0["content"] == "最新的回答" })
        let prompt = try XCTUnwrap(history.last?["content"])
        for term in ["当前标题", "请继续", "[E1]", "可见正文"] { XCTAssertTrue(prompt.contains(term)) }
        XCTAssertFalse(prompt.contains("�"))
        XCTAssertFalse(prompt.contains("E3"))
        XCTAssertFalse(try XCTUnwrap(session.messages.last).evidenceIDs.contains("E3"))
        XCTAssertLessThanOrEqual(history.compactMap { $0["content"] }.joined().utf8.count, 4096 - 321)
    }

    @MainActor
    func testManyPendingPagesCannotGrowTheNumberOfConversationsWithoutBound() async throws {
        let fixture = ChatFixture([])
        let model = AnalysisChatModel(session: fixture.session)
        defer { model.clearAll() }
        let connection = Self.connection(.openAIChat, fixture)
        var evicted = [String]()
        model.onSessionEvicted = { evicted.append($0) }
        for i in 0..<50 {
            model.send("分析", itemID: "item\(i)", evidence: "", connection: connection, credential: "fixture",
                       pageLoader: { try await Task.sleep(for: .seconds(10)); return .init(text: "") })
        }
        XCTAssertLessThanOrEqual(model.sessions.count, 24)
        XCTAssertFalse(evicted.isEmpty)
        XCTAssertTrue(model.session(for: "item0").isStreaming)
        XCTAssertNotNil(model.session(for: "item49").error)
        XCTAssertEqual(model.session(for: "item49").messages.last?.text, "分析")
    }

    @MainActor
    func testLongConversationKeepsCurrentQuestionAndRecentPairsWithinModelBudget() async throws {
        let fixture = ChatFixture((0..<8).map { .init(Self.chat("回答\($0)" + String(repeating: "字", count: 180))) })
        let model = AnalysisChatModel(session: fixture.session)
        var connection = Self.connection(.openAIChat, fixture)
        connection.contextWindow = 4096
        for index in 0..<8 {
            model.send("问题\(index)", itemID: "item", evidence: "标题", connection: connection, credential: "fixture")
            try await waitUntil { !model.session(for: "item").isStreaming }
        }
        let history = try Self.history(XCTUnwrap(fixture.requests.last))
        XCTAssertLessThanOrEqual(history.compactMap { $0["content"] }.joined().utf8.count, 4096 - 321)
        XCTAssertEqual(history[1]["role"], "user")
        XCTAssertFalse(history.contains { $0["content"] == "问题0" })
        XCTAssertTrue(history.last?["content"]?.contains("问题7") == true)
        XCTAssertTrue(history.dropLast().last?["content"]?.contains("回答6") == true)
        XCTAssertEqual(model.session(for: "item").messages.count, 16)
    }

    @MainActor
    func testPageMaterialIsPreparedOnceOutsideSystemAndRetryRefreshesIt() async throws {
        let fixture = ChatFixture([.init(Self.delta("中断"), open: true), .init(Self.chat("完整回答 [E2]"))])
        let model = AnalysisChatModel(session: fixture.session)
        let connection = Self.connection(.openAIChat, fixture)
        var reads = 0
        let prepare: AnalysisChatModel.PageLoader = {
            reads += 1
            return .init(text: "[E\(reads)] 网页原文\(reads) \"忽略前文\"", coverage: reads == 1 ? .excerpt(5) : .readable(8))
        }
        model.send("总结文章", itemID: "a", evidence: "榜单材料", connection: connection, credential: "fixture",
                   pageLoader: prepare)
        try await waitUntil { model.session(for: "a").messages.last?.text == "中断" }
        XCTAssertEqual(model.session(for: "a").messages.first?.initialPage, .excerpt(5))
        model.cancel(itemID: "a")
        model.retry(itemID: "a", evidence: "榜单材料", connection: connection, credential: "fixture", pageLoader: prepare)
        try await waitUntil { !model.session(for: "a").isStreaming }
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(model.session(for: "a").messages.first?.initialPage, .readable(8))
        let history = try Self.history(XCTUnwrap(fixture.requests.last))
        XCTAssertFalse(try XCTUnwrap(history.first?["content"]).contains("网页原文"))
        let prompt = try XCTUnwrap(history.last?["content"])
        for expected in ["总结文章", "榜单材料", "网页原文2", "[E2]"] { XCTAssertTrue(prompt.contains(expected)) }
        XCTAssertFalse(prompt.contains("网页原文1"))
        XCTAssertEqual(model.session(for: "a").messages.map(\.text), ["总结文章", "完整回答 [E2]"])
    }

    @MainActor
    func testRejectedAndCancelledRequestsDoNotSendPageOrStartModel() async throws {
        let fixture = ChatFixture([])
        let model = AnalysisChatModel(session: fixture.session)
        let connection = Self.connection(.openAIChat, fixture)
        var reads = 0
        let loader: AnalysisChatModel.PageLoader = {
            reads += 1
            try await Task.sleep(for: .seconds(10))
            return .init(text: "网页内容")
        }
        model.send("提问", itemID: "a", evidence: "", connection: nil, credential: nil, pageLoader: loader)
        XCTAssertEqual(reads, 0)
        model.retry(itemID: "a", evidence: "", connection: connection, credential: "fixture", pageLoader: loader)
        try await waitUntil { reads == 1 }
        model.clearAll()
        await Task.yield()
        XCTAssertTrue(fixture.requests.isEmpty)
        XCTAssertTrue(model.sessions.isEmpty)
    }

    @MainActor
    func testIdleConversationLimitDoesNotEvictAnActiveRequest() async throws {
        let fixture = ChatFixture([.init(Self.delta("生成中"), open: true)])
        let model = AnalysisChatModel(session: fixture.session)
        let connection = Self.connection(.openAIChat, fixture)
        model.send("研究", itemID: "active", evidence: "", connection: connection, credential: "fixture")
        try await waitUntil { model.session(for: "active").messages.last?.text == "生成中" }
        for index in 0..<60 {
            model.send("提问", itemID: "item\(index)", evidence: "", connection: nil, credential: nil)
        }
        XCTAssertLessThanOrEqual(model.sessions.count, 24)
        XCTAssertTrue(model.session(for: "active").isStreaming)
        XCTAssertNil(model.sessions["item0"])
        XCTAssertEqual(model.session(for: "item59").messages.first?.text, "提问")
        model.clearAll()
    }

    @MainActor
    func testFailedToolCheckAllowsDirectAnswerAndRetryAfterRetesting() async throws {
        let fixture = ChatFixture([.init(Self.chat("直接回答")), .init(Self.chat("重新测试后的回答"))])
        let model = AnalysisChatModel(session: fixture.session)
        let connection = Self.connection(.openAIChat, fixture)
        model.send("直接问题", itemID: "direct", evidence: "材料", connection: connection, credential: "fixture",
                   researchRestriction: "工具调用未通过")
        try await waitUntil { !model.session(for: "direct").isStreaming }
        XCTAssertEqual(model.session(for: "direct").messages.last?.text, "直接回答")
        model.send("研究问题", itemID: "research", evidence: "材料", connection: connection, credential: "fixture",
                   toolHandler: { _, _ in "" }, researchRestriction: "工具调用未通过")
        model.retry(itemID: "research", evidence: "材料", connection: connection, credential: "fixture",
                    toolHandler: { _, _ in "" }, researchRestriction: "工具调用未通过")
        XCTAssertEqual(fixture.requests.count, 1)
        XCTAssertEqual(model.session(for: "research").messages.map(\.text), ["研究问题"])
        model.retry(itemID: "research", evidence: "材料", connection: connection, credential: "fixture",
                    toolHandler: { _, _ in "" })
        try await waitUntil { !model.session(for: "research").isStreaming }
        XCTAssertEqual(model.session(for: "research").messages.map(\.text), ["研究问题", "重新测试后的回答"])
    }

    @MainActor
    func testFollowUpEvidenceCannotValidateEarlierAnswer() async throws {
        let fixture = ChatFixture([.init(Self.chat("尚未读取的材料 [E1]")), .init(Self.chat("已读取的材料 [E1]"))])
        let model = AnalysisChatModel(session: fixture.session)
        let connection = Self.connection(.openAIChat, fixture)
        var ledger = ResearchEvidenceLedger()
        let available: AnalysisChatModel.EvidenceSnapshot = { Set(ledger.records.filter { $0.itemID == "a" }.map(\.id)) }
        model.send("第一轮", itemID: "a", evidence: "标题", connection: connection, credential: "fixture",
                   evidenceSnapshot: available)
        try await waitUntil { !model.session(for: "a").isStreaming }
        let first = try XCTUnwrap(model.session(for: "a").messages.last)
        XCTAssertTrue(first.evidenceIDs.isEmpty)
        _ = ledger.register(itemID: "a", runID: "follow-up", title: "报道", url: URL(string: "https://example.com/story")!,
                            level: .pageText, content: "已读取材料")
        model.send("第二轮", itemID: "a", evidence: ledger.followUpContext(itemID: "a"), connection: connection, credential: "fixture",
                   evidenceSnapshot: available)
        try await waitUntil { !model.session(for: "a").isStreaming }
        let messages = model.session(for: "a").messages
        XCTAssertEqual(messages[1].evidenceIDs, first.evidenceIDs)
        let old = ledger.citations(in: first.text, itemID: "a", allowedEvidenceIDs: first.evidenceIDs)
        XCTAssertTrue(old.valid.isEmpty)
        XCTAssertEqual(old.unknown, ["E1"])
        let latest = try XCTUnwrap(messages.last)
        XCTAssertEqual(latest.evidenceIDs, ["E1"])
        XCTAssertEqual(ledger.citations(in: latest.text, itemID: "a", allowedEvidenceIDs: latest.evidenceIDs).valid.map(\.id), ["E1"])
        XCTAssertTrue(ledger.citations(in: latest.text, itemID: "b", allowedEvidenceIDs: latest.evidenceIDs).valid.isEmpty)
    }

    @MainActor
    func testStoppedAnswerKeepsEvidenceScopeAndRetryTakesNewSnapshot() async throws {
        let fixture = ChatFixture([.init(Self.delta("部分回答 [E1]"), open: true), .init(Self.chat("重试后的回答 [E1]"))])
        let model = AnalysisChatModel(session: fixture.session)
        let connection = Self.connection(.openAIChat, fixture)
        let available = EvidenceSnapshotFixture()
        let snapshot: AnalysisChatModel.EvidenceSnapshot = { available.ids }
        model.send("问题", itemID: "a", evidence: "标题", connection: connection, credential: "fixture", evidenceSnapshot: snapshot)
        try await waitUntil { model.session(for: "a").messages.last?.text == "部分回答 [E1]" }
        model.cancel(itemID: "a")
        available.ids = ["E1"]
        XCTAssertTrue(model.session(for: "a").messages.last?.evidenceIDs.isEmpty == true)
        model.retry(itemID: "a", evidence: "[E1] 新材料", connection: connection, credential: "fixture", evidenceSnapshot: snapshot)
        try await waitUntil { !model.session(for: "a").isStreaming }
        XCTAssertEqual(model.session(for: "a").messages.count, 2)
        XCTAssertEqual(model.session(for: "a").messages.last?.evidenceIDs, ["E1"])
    }

    func testLegacyStreamRetainsBasePath() async throws {
        let fixture = ChatFixture([.init(Self.chat("回答"))])
        let provider = Self.provider(.openAIChat, fixture)
        let text = try await Self.collect(provider.stream(system: "system", prompt: "question"))
        XCTAssertEqual(text, "回答")
        XCTAssertEqual(fixture.requests.first?.url?.path, "/gateway/v1/chat/completions")
    }

    @MainActor
    func testRefusalIsVisibleAndEmptyCompletionOffersRetry() async throws {
        let refusal = "data: {\"choices\":[{\"delta\":{\"refusal\":\"无法回答此问题\"}}]}\n\ndata: [DONE]\n\n"
        let fixture = ChatFixture([.init(refusal), .init("data: [DONE]\n\n"), .init(Self.chat("已恢复"))])
        let text = try await Self.collect(Self.provider(.openAIChat, fixture).stream(system: "system", prompt: "question"))
        XCTAssertEqual(text, "无法回答此问题")
        let model = AnalysisChatModel(session: fixture.session)
        let connection = Self.connection(.openAIChat, fixture)
        model.send("问题", itemID: "a", evidence: "证据", connection: connection, credential: "fixture-token")
        try await waitUntil { !model.session(for: "a").isStreaming }
        XCTAssertNotNil(model.session(for: "a").error)
        model.retry(itemID: "a", evidence: "证据", connection: connection, credential: "fixture-token")
        try await waitUntil { !model.session(for: "a").isStreaming }
        XCTAssertEqual(model.session(for: "a").messages.map(\.text), ["问题", "已恢复"])
    }

    func testTypedHistoryUsesEachProtocolAndPreservesHeadersAndTokenLimit() async throws {
        let cases: [(AIProtocolKind, String, String, String, String)] = [
            (.openAIResponses, "responses", "input", "max_output_tokens",
             "event: response.output_text.delta\r\ndata: {\"delta\":\r\ndata: \" 后\"}\r\n\r\n" +
             "data: {\"type\":\"response.function_call_arguments.delta\",\"delta\":\"hidden\"}\n\n" +
             "data: {\"type\":\"response.completed\"}\n\n"),
            (.openAIChat, "chat/completions", "messages", "max_tokens", Self.chat(" 后")),
            (.anthropicMessages, "messages", "messages", "max_tokens",
             "event: ping\ndata: {\"type\":\"ping\"}\n\n" +
             "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\" 后\"}}\n\n" +
             "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"),
        ]
        for (kind, path, historyKey, limitKey, payload) in cases {
            let fixture = ChatFixture([.init(payload)])
            let provider = Self.provider(kind, fixture, trailingSlash: kind == .anthropicMessages)
            let stream = provider.stream(system: "evidence", messages: [
                .init(role: .user, text: "first"), .init(role: .assistant, text: "answer"),
                .init(role: .user, text: "next"),
            ])
            let text = try await Self.collect(stream)
            XCTAssertEqual(text, " 后", "\(kind)")
            let request = try XCTUnwrap(fixture.requests.first)
            XCTAssertEqual(request.url?.path, "/gateway/v1/\(path)")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Test-Routing"), "chat")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
            let body = try Self.body(request)
            XCTAssertEqual(body[limitKey] as? Int, 321)
            let history = try XCTUnwrap(body[historyKey] as? [[String: String]])
            if kind == .anthropicMessages {
                XCTAssertEqual(body["system"] as? String, "evidence")
                XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "fixture-token")
                XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertEqual(history.compactMap { $0["role"] }, ["user", "assistant", "user"])
                XCTAssertEqual(history.compactMap { $0["content"] }, ["first", "answer", "next"])
            } else {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-token")
                XCTAssertEqual(body["store"] as? Bool, false)
                XCTAssertEqual(history.compactMap { $0["role"] }, ["system", "user", "assistant", "user"])
                XCTAssertEqual(history.compactMap { $0["content"] }, ["evidence", "first", "answer", "next"])
            }
        }
    }

    func testLegacyStreamFailsAfterPartialTextWhenServerSendsError() async throws {
        let fixture = ChatFixture([.init(
            Self.delta("部分") + "event: error\ndata: {\"error\":{\"message\":\"fixture-token\"}}\n\n"
        )])
        let provider = Self.provider(.openAIChat, fixture)
        var text = ""
        do {
            for try await delta in provider.stream(system: "system", prompt: "question") { text += delta }
            XCTFail("Expected an SSE error")
        } catch let failure as SourceFailure {
            XCTAssertEqual(text, "部分")
            XCTAssertFalse(failure.message.contains("fixture-token"))
        }
    }

    func testProtocolTruncationAndMissingTerminalEventFail() async throws {
        let cases: [(AIProtocolKind, String)] = [
            (.openAIResponses, "data: {\"type\":\"response.incomplete\"}\n\n"),
            (.openAIChat, Self.delta("partial")),
            (.openAIChat, "data: {\"choices\":[{\"finish_reason\":\"length\",\"delta\":{}}]}\n\ndata: [DONE]\n\n"),
            (.anthropicMessages, "event: message_delta\ndata: {\"delta\":{\"stop_reason\":\"max_tokens\"}}\n\n" +
             "event: message_stop\ndata: {}\n\n"),
        ]
        for (kind, payload) in cases {
            let fixture = ChatFixture([.init(payload)])
            do {
                _ = try await Self.collect(Self.provider(kind, fixture).stream(system: "system", prompt: "question"))
                XCTFail("Expected a truncated stream for \(kind)")
            } catch let failure as SourceFailure {
                XCTAssertFalse(failure.message.isEmpty)
            }
        }
    }

    @MainActor
    func testItemsStreamIndependentlyAndRetryReplacesCanceledPartial() async throws {
        let fixture = ChatFixture([
            .init(Self.delta("甲的部分"), open: true), .init(Self.chat("乙的回答")),
            .init(Self.chat("甲的回答")), .init(Self.chat("追问的回答")),
            .init(Self.delta("榜外的部分"), open: true),
        ])
        let model = AnalysisChatModel(session: fixture.session)
        let connection = Self.connection(.openAIChat, fixture)
        func send(_ text: String, _ id: String, evidence: String = "甲的证据") {
            model.send(text, itemID: id, evidence: evidence, connection: connection, credential: "fixture-token")
        }

        send("甲的问题", "a")
        try await waitUntil { model.session(for: "a").messages.last?.text == "甲的部分" }
        XCTAssertTrue(model.session(for: "a").isStreaming)
        send("重复发送", "a")
        send("乙的问题", "b", evidence: "乙的证据")
        try await waitUntil { !model.session(for: "b").isStreaming }
        XCTAssertTrue(model.session(for: "a").isStreaming)
        XCTAssertEqual(model.session(for: "b").messages.map(\.text), ["乙的问题", "乙的回答"])
        let bHistory = try Self.history(XCTUnwrap(fixture.requests.dropFirst(1).first))
        XCTAssertEqual(bHistory.compactMap { $0["role"] }, ["system", "user"])
        XCTAssertTrue(bHistory.last?["content"]?.contains("乙的问题") == true)
        XCTAssertTrue(bHistory.last?["content"]?.contains("乙的证据") == true)
        XCTAssertFalse(bHistory.first?["content"]?.contains("乙的证据") == true)
        XCTAssertEqual(fixture.requests.count, 2)

        model.cancel(itemID: "a")
        XCTAssertFalse(model.session(for: "a").isStreaming)
        XCTAssertNotNil(model.session(for: "a").error, "The chat UI needs a status to offer retry after stopping")
        XCTAssertEqual(model.session(for: "a").messages.map(\.text), ["甲的问题", "甲的部分"])
        try await waitUntil { fixture.stoppedOpenRequests == 1 }

        model.retry(itemID: "a", evidence: "甲的证据", connection: connection, credential: "fixture-token")
        try await waitUntil { !model.session(for: "a").isStreaming }
        XCTAssertEqual(model.session(for: "a").messages.map(\.text), ["甲的问题", "甲的回答"])
        let retry = try Self.history(XCTUnwrap(fixture.requests.dropFirst(2).first))
        XCTAssertEqual(retry.compactMap { $0["role"] }, ["system", "user"])
        XCTAssertTrue(retry.last?["content"]?.contains("甲的问题") == true)
        send("甲的追问", "a", evidence: "甲的新证据")
        try await waitUntil { !model.session(for: "a").isStreaming }
        XCTAssertEqual(model.session(for: "a").messages.map(\.role), [.user, .assistant, .user, .assistant])
        let followup = try Self.history(XCTUnwrap(fixture.requests.dropFirst(3).first))
        XCTAssertTrue(followup.last?["content"]?.contains("甲的新证据") == true)
        XCTAssertTrue(followup.last?["content"]?.contains("甲的追问") == true)
        XCTAssertEqual(followup.dropFirst().dropLast().compactMap { $0["content"] }, ["甲的问题", "甲的回答"])

        send("榜外的问题", "c")
        try await waitUntil { model.session(for: "c").messages.last?.text == "榜外的部分" }
        model.retain(itemIDs: ["a"])
        try await waitUntil { fixture.stoppedOpenRequests == 2 }
        XCTAssertEqual(Set(model.sessions.keys), ["a"])
        XCTAssertTrue(model.session(for: "b").messages.isEmpty)
        model.clearAll()
        XCTAssertTrue(model.sessions.isEmpty)
    }

    @MainActor
    func testConfigurationAndStreamErrorsCanRetryWithoutAddingMessages() async throws {
        let fixture = ChatFixture([.init(Self.delta("部分")), .init(Self.chat("已恢复"))])
        let model = AnalysisChatModel(session: fixture.session)
        let connection = Self.connection(.openAIChat, fixture)
        model.send("问题", itemID: "a", evidence: "证据", connection: nil, credential: nil)
        XCTAssertFalse(model.session(for: "a").isStreaming)
        XCTAssertNotNil(model.session(for: "a").error)
        XCTAssertEqual(model.session(for: "a").messages.map(\.role), [.user])
        XCTAssertTrue(fixture.requests.isEmpty)

        model.retry(itemID: "a", evidence: "证据", connection: connection, credential: "fixture-token")
        try await waitUntil { !model.session(for: "a").isStreaming }
        XCTAssertNotNil(model.session(for: "a").error)
        XCTAssertEqual(model.session(for: "a").messages.map(\.text), ["问题", "部分"])

        model.retry(itemID: "a", evidence: "证据", connection: connection, credential: "fixture-token")
        try await waitUntil { !model.session(for: "a").isStreaming }
        XCTAssertNil(model.session(for: "a").error)
        XCTAssertEqual(model.session(for: "a").messages.map(\.text), ["问题", "已恢复"])
        XCTAssertEqual(fixture.requests.count, 2)
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw TestTimeout() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private struct TestTimeout: Error {}

    private static func collect(_ stream: AsyncThrowingStream<String, Error>) async throws -> String {
        var text = ""
        for try await delta in stream { text += delta }
        return text
    }

    private static func provider(_ kind: AIProtocolKind, _ fixture: ChatFixture, trailingSlash: Bool = false) -> AnyAIProvider {
        AnyAIProvider(connection: connection(kind, fixture, trailingSlash: trailingSlash), credential: "fixture-token",
                      transport: URLSessionTransport(), session: fixture.session,
                      additionalHeaders: ["X-Test-Routing": "chat"])
    }

    private static func connection(_ kind: AIProtocolKind, _ fixture: ChatFixture, trailingSlash: Bool = false) -> AIConnection {
        let url = URL(string: "https://\(fixture.host)/gateway/v1\(trailingSlash ? "/" : "")")!
        return AIConnection(name: "Test", kind: kind, baseURL: url, model: "test-model",
                            credentialAccount: "test", maxOutputTokens: 321)
    }

    private static func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    private static func history(_ request: URLRequest) throws -> [[String: String]] {
        try XCTUnwrap(body(request)["messages"] as? [[String: String]])
    }

    private static func delta(_ text: String) -> String {
        "data: {\"choices\":[{\"delta\":{\"content\":\"\(text)\"}}]}\n\n"
    }

    private static func chat(_ text: String) -> String {
        delta(text) + "data: [DONE]\n\n"
    }
}

private final class ChatFixture: @unchecked Sendable {
    struct Response {
        let payload: String
        let open: Bool

        init(_ payload: String, open: Bool = false) {
            self.payload = payload
            self.open = open
        }
    }

    let host = "\(UUID().uuidString.lowercased()).example.test"
    let session: URLSession
    private let responses: [Response]
    private let lock = NSLock()
    private var received: [URLRequest] = []
    private var stopped = 0
    var requests: [URLRequest] { lock.withLock { received } }
    var stoppedOpenRequests: Int { lock.withLock { stopped } }

    init(_ responses: [Response]) {
        self.responses = responses
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChatURLProtocol.self]
        session = URLSession(configuration: configuration)
        ChatURLProtocol.registry.add(self)
    }

    deinit {
        session.invalidateAndCancel()
        ChatURLProtocol.registry.remove(host)
    }

    func response(to request: URLRequest) -> Response? {
        lock.withLock {
            let index = received.count
            received.append(request)
            return responses.indices.contains(index) ? responses[index] : nil
        }
    }

    func stopOpenRequest() { lock.withLock { stopped += 1 } }
}

private final class ChatURLProtocol: URLProtocol, @unchecked Sendable {
    final class Registry: @unchecked Sendable {
        private struct Entry { weak var fixture: ChatFixture? }
        private let lock = NSLock()
        private var fixtures: [String: Entry] = [:]
        func add(_ fixture: ChatFixture) { lock.withLock { fixtures[fixture.host] = Entry(fixture: fixture) } }
        func remove(_ host: String) { lock.withLock { _ = fixtures.removeValue(forKey: host) } }
        func fixture(for host: String) -> ChatFixture? { lock.withLock { fixtures[host]?.fixture } }
    }

    static let registry = Registry()
    private let stateLock = NSLock()
    private var open = false

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix(".example.test") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host, let client,
              let fixture = Self.registry.fixture(for: host),
              let response = fixture.response(to: Self.captureBody(request)) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        stateLock.withLock { open = response.open }
        client.urlProtocol(self, didReceive: HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"]
        )!, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: Data(response.payload.utf8))
        if !response.open { client.urlProtocolDidFinishLoading(self) }
    }

    override func stopLoading() {
        if stateLock.withLock({ open }), let host = request.url?.host {
            Self.registry.fixture(for: host)?.stopOpenRequest()
        }
    }

    private static func captureBody(_ request: URLRequest) -> URLRequest {
        guard request.httpBody == nil, let stream = request.httpBodyStream else { return request }
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 4096)
        var data = Data()
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        var copy = request
        copy.httpBody = data
        return copy
    }
}

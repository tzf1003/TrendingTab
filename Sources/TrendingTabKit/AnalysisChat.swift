import Combine
import Foundation
import TrendingTabCore
import TrendingTabIntelligence
import TrendingTabNetworking

public enum AnalysisChatRole: Sendable { case user, assistant }

public struct AnalysisChatMessage: Identifiable, Sendable, Equatable {
    public var id: UUID
    public var role: AnalysisChatRole
    public var text: String
    public var evidenceIDs: Set<String>
    public internal(set) var initialPage: AnalysisPageMaterial.Coverage?
    public fileprivate(set) var isIncomplete = false

    public init(id: UUID = UUID(), role: AnalysisChatRole, text: String, evidenceIDs: Set<String> = []) {
        self.id = id
        self.role = role
        self.text = text
        self.evidenceIDs = evidenceIDs
    }
}

public struct AnalysisChatSession: Sendable, Equatable {
    public var messages: [AnalysisChatMessage]
    public var isStreaming: Bool
    public var error: String?
    public var activity: String?
    public var activityLog: [String]
    public var usageTokens: Int
    public var estimatedUsage: Bool
    public var contextShortened = false
    public var reducedTools = false
    public fileprivate(set) var canRetry = false
    public var modelRequests: Int

    public init(messages: [AnalysisChatMessage] = [], isStreaming: Bool = false, error: String? = nil, activity: String? = nil,
                usageTokens: Int = 0, estimatedUsage: Bool = false, modelRequests: Int = 0, activityLog: [String] = []) {
        self.messages = messages
        self.isStreaming = isStreaming
        self.error = error
        self.activity = activity
        self.activityLog = activityLog
        self.usageTokens = usageTokens
        self.estimatedUsage = estimatedUsage
        self.modelRequests = modelRequests
    }
}

@MainActor
public final class AnalysisChatModel: ObservableObject {
    public static let maximumQuestionBytes = 120_000
    private static let maximumAnswerBytes = 256_000
    private static let maximumPendingRequests = 4
    public typealias ToolHandler = @MainActor @Sendable (AgentStreamEvent.ToolRequest, String) async throws -> String
    public typealias PageLoader = @MainActor @Sendable () async throws -> AnalysisPageMaterial
    public typealias EvidenceSnapshot = @MainActor @Sendable () -> Set<String>
    @Published public private(set) var sessions: [String: AnalysisChatSession] = [:]

    private struct Run {
        let answerID: UUID
        let task: Task<Void, Never>
    }

    private var runs: [String: Run] = [:]
    private var recentItems: [String] = []
    public var onSessionEvicted: (@MainActor (String) -> Void)?

    private func touch(_ itemID: String) {
        recentItems.removeAll { $0 == itemID }
        recentItems.append(itemID)
        while recentItems.count > 24, let oldest = recentItems.first(where: { $0 != itemID && runs[$0] == nil }) {
            clear(itemID: oldest)
            onSessionEvicted?(oldest)
        }
    }
    private let networkSession: URLSession
    private let additionalHeaders: [String: String]
    private let agentBridge: AgentBridge?
    public var supportsResearch: Bool { agentBridge != nil }

    public init(session: URLSession = .shared, additionalHeaders: [String: String] = [:]) {
        networkSession = session
        self.additionalHeaders = additionalHeaders
        agentBridge = nil
    }

    public init(agentBridge: AgentBridge) {
        networkSession = .shared
        additionalHeaders = [:]
        self.agentBridge = agentBridge
    }

    deinit {
        for run in runs.values { run.task.cancel() }
    }

    public func session(for itemID: String) -> AnalysisChatSession {
        sessions[itemID] ?? AnalysisChatSession()
    }

    public func send(_ text: String, itemID: String, evidence: String, connection: AIConnection?, credential: String?,
                     headers: [String: String] = [:],
                     mcpServers: [AgentMCPServer] = [], researchContext: String = "",
                     toolHandler: ToolHandler? = nil, researchRestriction: String? = nil, pageLoader: PageLoader? = nil,
                     onRunFinished: (@MainActor @Sendable (String) -> Void)? = nil,
                     evidenceSnapshot: @escaping EvidenceSnapshot = { [] }) {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, runs[itemID] == nil else { return }
        var state = session(for: itemID)
        guard question.utf8.count <= Self.maximumQuestionBytes else {
            touch(itemID)
            configurationError("问题过长，请精简后重新发送。", itemID: itemID, state: state, canRetry: false)
            return
        }
        if state.messages.last?.role == .assistant, state.messages.last?.text.isEmpty == true {
            state.messages.removeLast()
        }
        state.messages.append(AnalysisChatMessage(role: .user, text: question))
        start(state, itemID: itemID, evidence: evidence, connection: connection, credential: credential, headers: headers, mcpServers: mcpServers, researchContext: researchContext, pageLoader: pageLoader, toolHandler: toolHandler, researchRestriction: researchRestriction, onRunFinished: onRunFinished, evidenceSnapshot: evidenceSnapshot)
    }

    public func retry(itemID: String, evidence: String, connection: AIConnection?, credential: String?,
                      headers: [String: String] = [:],
                      mcpServers: [AgentMCPServer] = [], researchContext: String = "",
                      toolHandler: ToolHandler? = nil, researchRestriction: String? = nil, pageLoader: PageLoader? = nil,
                      onRunFinished: (@MainActor @Sendable (String) -> Void)? = nil,
                      evidenceSnapshot: @escaping EvidenceSnapshot = { [] }) {
        guard runs[itemID] == nil, let state = sessions[itemID], state.canRetry, !state.messages.isEmpty else { return }
        start(state, itemID: itemID, evidence: evidence, connection: connection, credential: credential, headers: headers, mcpServers: mcpServers, researchContext: researchContext, pageLoader: pageLoader, toolHandler: toolHandler, researchRestriction: researchRestriction, onRunFinished: onRunFinished, evidenceSnapshot: evidenceSnapshot)
    }

    public func cancel(itemID: String) {
        guard var state = sessions[itemID], let run = runs.removeValue(forKey: itemID) else { return }
        run.task.cancel()
        state.isStreaming = false
        state.activity = nil
        state.error = "已停止生成，可以重试。"
        state.canRetry = true
        sessions[itemID] = state
    }

    public func clear(itemID: String) {
        runs.removeValue(forKey: itemID)?.task.cancel()
        sessions.removeValue(forKey: itemID)
        recentItems.removeAll { $0 == itemID }
    }

    public func clearAll() {
        for run in runs.values { run.task.cancel() }
        runs.removeAll()
        sessions.removeAll()
        recentItems.removeAll()
    }

    public func retain(itemIDs: Set<String>) {
        for id in recentItems where !itemIDs.contains(id) {
            clear(itemID: id)
            onSessionEvicted?(id)
        }
    }

    private func start(_ current: AnalysisChatSession, itemID: String, evidence: String,
                       connection: AIConnection?, credential: String?, headers: [String: String], mcpServers: [AgentMCPServer],
                       researchContext: String, pageLoader: PageLoader?, toolHandler: ToolHandler?, researchRestriction: String?,
                       onRunFinished: (@MainActor @Sendable (String) -> Void)?, evidenceSnapshot: @escaping EvidenceSnapshot) {
        touch(itemID)
        var state = current
        // Keep the retry target and the newest complete exchanges.
        let messageLimit = state.messages.last?.role == .assistant ? 80 : 79
        while state.messages.count > messageLimit || (state.messages.count > 2 &&
            state.messages.reduce(0, { $0 + $1.text.utf8.count }) > 512_000) {
            state.messages.removeFirst()
            if state.messages.first?.role == .assistant { state.messages.removeFirst() }
        }
        guard runs.count < Self.maximumPendingRequests else {
            configurationError("已有 4 个问题正在处理，稍后可重试。", itemID: itemID, state: state)
            return
        }
        if toolHandler != nil, let researchRestriction {
            configurationError(researchRestriction, itemID: itemID, state: state)
            return
        }
        guard let connection else {
            configurationError("请先配置用于新闻分析的 AI 连接。", itemID: itemID, state: state)
            return
        }
        guard let credential, !credential.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            configurationError("请为新闻分析的 AI 连接配置凭据。", itemID: itemID, state: state)
            return
        }

        // A retry replaces only the answer to the last question.
        if state.messages.last?.role == .assistant { state.messages.removeLast() }
        guard let questionIndex = state.messages.indices.last, state.messages[questionIndex].role == .user else { return }
        state.messages[questionIndex].initialPage = nil
        let conversation = state.messages
        let previousEstimatedUsage = state.estimatedUsage
        state.contextShortened = false
        let answer = AnalysisChatMessage(role: .assistant, text: "")
        state.messages.append(answer)
        state.isStreaming = true
        state.canRetry = false
        state.error = nil
        state.activity = nil

        let provider = AnyAIProvider(connection: connection, credential: credential, transport: URLSessionTransport(),
                                     session: networkSession, additionalHeaders: additionalHeaders.merging(headers) { _, new in new })
        let tools = toolHandler == nil ? [] : AnalysisContext.tools(for: connection, hasMCP: !mcpServers.isEmpty)
        let activeMCPServers = tools.contains(.mcpCallTool) ? mcpServers : []
        state.reducedTools = !tools.isEmpty && !tools.contains(.observeAIPage)
        let task = Task { [weak self] in
            var activeRunID: String?
            var incompleteEvidence: Set<String>?
            defer { if let activeRunID { onRunFinished?(activeRunID) } }
            do {
                try Task.checkCancellation()
                if pageLoader != nil { self?.setActivity("正在提取网页正文…", itemID: itemID, answerID: answer.id) }
                let context = try await AnalysisContext.prepare(conversation: conversation, reports: evidence, research: researchContext,
                                                               connection: connection, tools: tools, servers: activeMCPServers,
                                                               loadPage: pageLoader)
                try Task.checkCancellation()
                let history = context.messages
                let system = context.system
                self?.setActivity(nil, itemID: itemID, answerID: answer.id)
                self?.sessions[itemID]?.contextShortened = context.shortened
                self?.sessions[itemID]?.messages[questionIndex].initialPage = context.initialPage
                if let agentBridge = self?.agentBridge {
                    // Each run receives a complete typed conversation. It can be safely retried
                    // even when the previous model response was interrupted midway.
                    let sessionID = UUID().uuidString
                    guard let question = history.last, question.role == .user else {
                        throw SourceFailure.unavailable("对话内容无效，请重新提问。")
                    }
                    let stream = try await agentBridge.run(sessionID: sessionID, connection: connection,
                                                           credential: credential, prompt: question.text, system: system, headers: headers,
                                                           history: Array(history.dropLast()),
                                                           tools: tools,
                                                           mcpServers: activeMCPServers,
                                                           ephemeral: true, continueResearch: !tools.isEmpty)
                    var receivedText = false
                    var outputBytes = 0
                    var recordedTokens = 0
                    var recordedRequests = 0
                    var receivedUsageProgress = false
                    var visibleIDs = evidenceSnapshot().intersection(context.evidenceIDs)
                    for try await event in stream {
                        try Task.checkCancellation()
                        activeRunID = event.runID
                        if event.type == "research_continuation" {
                            incompleteEvidence = visibleIDs
                            self?.setActivity("正在根据已有资料补全回答…", itemID: itemID, answerID: answer.id)
                        } else if event.type == "text_delta", let delta = event.text {
                            receivedText = receivedText || !delta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            outputBytes += delta.utf8.count
                            guard outputBytes <= Self.maximumAnswerBytes else { throw SourceFailure.unavailable("回答过长，请缩小问题范围后重试。") }
                            self?.append(delta, itemID: itemID, answerID: answer.id, evidenceIDs: visibleIDs)
                        } else if let request = event.toolRequest {
                            let activity = switch request.name {
                            case AgentToolName.currentHotTopics.rawValue: "正在查看当前热榜…"
                            case "mcp_authorize": "等待扩展工具调用确认…"
                            case AgentToolName.submitAIForm.rawValue, AgentToolName.clickAIButton.rawValue, AgentToolName.fillAIField.rawValue: "等待确认页面操作…"
                            case AgentToolName.listAIPages.rawValue: "正在查看研究标签…"
                            case AgentToolName.waitForLogin.rawValue: "等待完成登录或验证…"
                            case AgentToolName.requestUserPage.rawValue: "等待页面读取授权…"
                            case AgentToolName.searchWeb.rawValue: "正在搜索相关报道…"
                            case AgentToolName.readAIPage.rawValue, AgentToolName.readPublicArticle.rawValue: "正在读取研究页面…"
                            case AgentToolName.findAIPage.rawValue: "正在查找页面内容…"
                            case AgentToolName.observeAIPage.rawValue: "正在观察研究页面…"
                            case AgentToolName.scrollAIPage.rawValue: "正在滚动研究页面…"
                            case AgentToolName.expandAISection.rawValue: "等待确认展开网页区域…"
                            case AgentToolName.mcpListTools.rawValue: "正在查看扩展工具…"
                            case AgentToolName.mcpCallTool.rawValue: "正在调用扩展工具…"
                            default: "正在打开研究页面…"
                            }
                            self?.setActivity(activity, itemID: itemID, answerID: answer.id)
                            let limit = min(100_000, max(512, (max(0, connection.contextWindow) - max(1, connection.maxOutputTokens)) / 2))
                            let result: String
                            do {
                                result = try await AnalysisMaterialBudget.$pageBytes.withValue(limit) {
                                    try await toolHandler?(request, event.runID) ?? "此工具不可用。"
                                }
                            }
                            catch { try Task.checkCancellation(); result = "工具执行失败，请调整研究方式。" }
                            try Task.checkCancellation()
                            let bounded = AgentBridge.toolResult(result, byteLimit: limit)
                            visibleIDs.formUnion(evidenceSnapshot().intersection(ResearchEvidenceLedger.citationIDs(in: bounded)))
                            try await agentBridge.respondToTool(runID: event.runID, requestID: request.requestID, text: bounded)
                            self?.setActivity(nil, itemID: itemID, answerID: answer.id)
                        } else if event.type == "usage_progress", let tokens = event.accountedTokens,
                                  let requests = event.modelRequests, let estimated = event.estimatedUsage,
                                  tokens >= 0, requests >= recordedRequests {
                            receivedUsageProgress = true
                            self?.replaceRunUsage(tokens: tokens, requests: requests, previousTokens: recordedTokens,
                                                  previousRequests: recordedRequests, estimated: previousEstimatedUsage || estimated,
                                                  itemID: itemID, answerID: answer.id)
                            recordedTokens = tokens
                            recordedRequests = requests
                        } else if event.type == "error" {
                            throw AgentBridgeError.unavailable(event.message ?? "Agent 运行失败，请重试。")
                        } else if event.type == "completed" {
                            let estimated = (event.usage?.totalTokens ?? 0) <= 0
                            let tokens = estimated ? system.utf8.count + history.reduce(0) { $0 + $1.text.utf8.count } + outputBytes : (event.usage?.totalTokens ?? 0)
                            if !receivedUsageProgress {
                                self?.addUsage(tokens: tokens, estimated: estimated, requests: event.modelRequests ?? 1, itemID: itemID, answerID: answer.id)
                            }
                            if event.stopReason == "length" {
                                guard !tools.isEmpty else { throw SourceFailure.unavailable("模型输出已截断，请重试。") }
                                incompleteEvidence = visibleIDs
                                throw SourceFailure.unavailable(receivedText
                                    ? "已达模型输出上限。可追问「继续写完」或调高连接的最大输出。"
                                    : "模型已达输出上限，未生成正文。请调高连接的最大输出后重试。")
                            }
                        }
                    }
                    guard receivedText else { throw SourceFailure.unavailable("模型未返回文本，请重试。") }
                } else {
                    let visibleIDs = evidenceSnapshot().intersection(context.evidenceIDs)
                    var outputBytes = 0
                    for try await delta in provider.stream(system: system, messages: history) {
                        try Task.checkCancellation()
                        outputBytes += delta.utf8.count
                        guard outputBytes <= Self.maximumAnswerBytes else { throw SourceFailure.unavailable("回答过长，请缩小问题范围后重试。") }
                        self?.append(delta, itemID: itemID, answerID: answer.id, evidenceIDs: visibleIDs)
                    }
                }
                try Task.checkCancellation()
                self?.finish(itemID: itemID, answerID: answer.id, error: nil)
            } catch {
                guard !Task.isCancelled else { return }
                let message = (error as? SourceFailure)?.message ?? (error as? AgentBridgeError)?.errorDescription ?? "AI 对话中断，请重试。"
                self?.finish(itemID: itemID, answerID: answer.id, error: message, incompleteEvidence: incompleteEvidence)
            }
        }
        runs[itemID] = Run(answerID: answer.id, task: task)
        sessions[itemID] = state
    }

    private func setActivity(_ activity: String?, itemID: String, answerID: UUID) {
        guard runs[itemID]?.answerID == answerID else { return }
        sessions[itemID]?.activity = activity
        if let activity {
            sessions[itemID]?.activityLog.append(activity)
            if let count = sessions[itemID]?.activityLog.count, count > 100 {
                sessions[itemID]?.activityLog.removeFirst(count - 100)
            }
        }
    }

    private func addUsage(tokens: Int, estimated: Bool, requests: Int, itemID: String, answerID: UUID) {
        guard runs[itemID]?.answerID == answerID else { return }
        sessions[itemID]?.usageTokens += max(0, tokens)
        sessions[itemID]?.modelRequests += max(0, requests)
        if estimated { sessions[itemID]?.estimatedUsage = true }
    }

    private func replaceRunUsage(tokens: Int, requests: Int, previousTokens: Int, previousRequests: Int,
                                 estimated: Bool, itemID: String, answerID: UUID) {
        guard runs[itemID]?.answerID == answerID, var state = sessions[itemID] else { return }
        state.usageTokens = max(0, state.usageTokens - previousTokens + tokens)
        state.modelRequests = max(0, state.modelRequests - previousRequests + requests)
        state.estimatedUsage = estimated
        sessions[itemID] = state
    }

    private func configurationError(_ message: String, itemID: String, state: AnalysisChatSession, canRetry: Bool = true) {
        var state = state
        state.error = message
        state.canRetry = canRetry
        sessions[itemID] = state
    }

    private func append(_ delta: String, itemID: String, answerID: UUID, evidenceIDs: Set<String>) {
        guard runs[itemID]?.answerID == answerID,
              let index = sessions[itemID]?.messages.indices.last else { return }
        sessions[itemID]?.messages[index].text += delta
        // Freeze the evidence available when this answer receives text. Later
        // research must not retroactively validate an earlier answer's IDs.
        if sessions[itemID]?.messages[index].evidenceIDs != evidenceIDs {
            sessions[itemID]?.messages[index].evidenceIDs = evidenceIDs
        }
    }

    private func finish(itemID: String, answerID: UUID, error: String?, incompleteEvidence: Set<String>? = nil) {
        guard runs[itemID]?.answerID == answerID, var state = sessions[itemID] else { return }
        runs.removeValue(forKey: itemID)
        if let incompleteEvidence, let index = state.messages.indices.last {
            state.messages[index].isIncomplete = true
            // Keep a partial answer's original citation scope. A reasoning-only
            // response still has sources even when no text delta was emitted.
            if state.messages[index].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                state.messages[index].text = ""
                state.messages[index].evidenceIDs = incompleteEvidence
            }
        }
        state.isStreaming = false
        state.activity = nil
        state.error = error
        state.canRetry = error != nil
        sessions[itemID] = state
    }
}

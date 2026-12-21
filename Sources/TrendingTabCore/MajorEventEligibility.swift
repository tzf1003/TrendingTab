import Foundation

public extension TabFilter {
    static let defaultMajorEventDefinition = "判断时考虑公共影响范围、变化是否实质且持续、对公共治理或重要组织的影响，以及材料的确认程度。重要人物、政府领导人或重要组织负责人的辞职、离任、任命和接任属于重点候选。日常人员流动、个人职场讨论、假设提问和历史回顾应结合实际影响判断。"

    var majorEventDefinition: String { semanticPrompt?.trimmedNonEmpty() ?? Self.defaultMajorEventDefinition }

    var majorEventDefinitionID: String? {
        majorEventDefinition == Self.defaultMajorEventDefinition ? nil : majorEventDefinition.sha256Prefix
    }
}

/// The publication contract shared by the major-events list and notifications.
public enum MajorEventEligibility {
    public static let currentAssessmentVersion = 3

    /// Version 2 and older stored scores for the original default rule only.
    /// Keep a recorded negative decision when carrying forward an assessment.
    public static func hasAssessment(_ event: EventCluster, forDefinitionID id: String?) -> Bool {
        event.assessmentDefinitionID == id &&
            (event.matchesDefinition != nil || (id == nil && (event.assessmentVersion ?? 0) < 3))
    }

    public static func passes(_ event: EventCluster, filter: TabFilter) -> Bool {
        event.status == "major" && qualifies(event, filter: filter)
    }

    public static func qualifies(_ event: EventCluster, filter: TabFilter) -> Bool {
        hasAssessment(event, forDefinitionID: filter.majorEventDefinitionID) && event.matchesDefinition != false &&
            meetsAssessmentThresholds(event, filter: filter) && hasRequiredEvidence(event, filter: filter)
    }

    public static func qualifies(importance: Int?, confidence: Double?, citedSources: Set<String>, filter: TabFilter) -> Bool {
        guard let importance, let confidence else { return false }
        return importance >= filter.minimumImportance && confidence >= filter.minimumConfidence &&
            evidencePasses(citedSources, independentCount: nil, filter: filter)
    }

    public static func meetsAssessmentThresholds(_ event: EventCluster, filter: TabFilter) -> Bool {
        guard let importance = event.importance, let confidence = event.confidence else { return false }
        return importance >= filter.minimumImportance && confidence >= filter.minimumConfidence
    }

    public static func hasRequiredEvidence(_ event: EventCluster, filter: TabFilter) -> Bool {
        evidencePasses(Set(event.assessmentSourceIDs ?? []), independentCount: event.assessmentIndependentSourceCount, filter: filter)
    }

    private static func evidencePasses(_ sources: Set<String>, independentCount: Int?, filter: TabFilter) -> Bool {
        min(sources.count, independentCount ?? sources.count) >= max(1, filter.minimumIndependentSources) ||
            !sources.isDisjoint(with: filter.authoritativeSourceIDs)
    }

    /// Match each platform to a different article. Counting the two sets
    /// separately overcounts A→x, B→x, C→y, C→z. Greedy first URL selection
    /// also undercounts A→x, A→y, B→x when A can instead supply y.
    public static func independentReports(_ reports: [StoredItem]) -> [StoredItem] {
        guard reports.count > 1 else { return reports }
        let urls = reports.map { NormalizedItem.canonical($0.item.url) }
        let bySource = Dictionary(grouping: reports.indices) { reports[$0].item.sourceID }
        var matched: [String: Int] = [:]
        func assign(_ source: String, visited: inout Set<String>) -> Bool {
            for index in bySource[source] ?? [] {
                let url = urls[index]
                guard visited.insert(url).inserted else { continue }
                if let previous = matched[url], !assign(reports[previous].item.sourceID, visited: &visited) { continue }
                matched[url] = index
                return true
            }
            return false
        }
        var tried = Set<String>()
        for report in reports where tried.insert(report.item.sourceID).inserted {
            var visited = Set<String>()
            _ = assign(report.item.sourceID, visited: &visited)
        }
        return matched.values.sorted().map { reports[$0] }
    }

    public static func independentSourceCount(_ reports: [StoredItem]) -> Int {
        independentReports(reports).count
    }
}

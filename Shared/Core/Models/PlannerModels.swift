import Foundation

nonisolated struct PlannerSummary: Codable, Identifiable, Equatable, Sendable {
    let planId: String
    let title: String
    let repoPath: String
    let status: String
    let initiatorSessionRef: String?
    let updatedAt: String
    let nodeCount: Int
    let passedNodes: Int
    let e2eTotal: Int
    let e2ePassed: Int

    var id: String { planId }

    enum CodingKeys: String, CodingKey {
        case planId = "plan_id"
        case title
        case repoPath = "repo_path"
        case status
        case initiatorSessionRef = "initiator_session_ref"
        case updatedAt = "updated_at"
        case nodeCount = "node_count"
        case passedNodes = "passed_nodes"
        case e2eTotal = "e2e_total"
        case e2ePassed = "e2e_passed"
    }
}

nonisolated struct PlannerListResponse: Codable, Sendable {
    let plans: [PlannerSummary]
}

nonisolated struct PlannerActionResponse: Codable, Sendable {
    let ok: Bool
    let planId: String?
    let status: String?
    let resetNodes: [String]?

    enum CodingKeys: String, CodingKey {
        case ok
        case planId = "plan_id"
        case status
        case resetNodes = "reset_nodes"
    }
}

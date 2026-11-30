import Foundation

@MainActor extension RemoteClient {
    func workflowList(status: String? = nil, limit: Int = 50) async throws -> WorkflowListResponse {
        var params: [String: Any] = ["limit": limit]
        if let status, !status.isEmpty {
            params["status"] = status
        }
        return try await call(WireProtocol.mWorkflowList, params: params, as: WorkflowListResponse.self)
    }

    func workflowWatch(status: String? = nil, limit: Int = 50) async throws -> WorkflowListResponse {
        var params: [String: Any] = ["limit": limit]
        if let status, !status.isEmpty {
            params["status"] = status
        }
        return try await call(WireProtocol.mWorkflowWatch, params: params, as: WorkflowListResponse.self)
    }

    func workflowUnwatch() async throws {
        _ = try await call(WireProtocol.mWorkflowUnwatch, params: [:])
    }

    func workflowSubscribe(wfID: String, afterSeq: Int? = nil) async throws -> WorkflowGraphSnapshot {
        var params: [String: Any] = ["wf_id": wfID]
        if let afterSeq {
            params["after_seq"] = afterSeq
        }
        return try await call(WireProtocol.mWorkflowSubscribe, params: params, as: WorkflowGraphSnapshot.self)
    }

    func workflowUnsubscribe(wfID: String) async throws {
        _ = try await call(WireProtocol.mWorkflowUnsubscribe, params: ["wf_id": wfID])
    }

    func workflowStepDetail(wfID: String, nodeID: String) async throws -> WorkflowStepDetail {
        try await call(
            WireProtocol.mWorkflowStepDetail,
            params: ["wf_id": wfID, "node_id": nodeID],
            as: WorkflowStepDetail.self
        )
    }

    func workflowControl(
        wfID: String,
        action: String,
        stepKey: String? = nil,
        target: String? = nil
    ) async throws -> WorkflowControlResponse {
        var params: [String: Any] = ["wf_id": wfID, "action": action]
        if let stepKey, !stepKey.isEmpty {
            params["step_key"] = stepKey
        }
        if let target, !target.isEmpty {
            params["target"] = target
        }
        return try await call(WireProtocol.mWorkflowControl, params: params, as: WorkflowControlResponse.self)
    }
}

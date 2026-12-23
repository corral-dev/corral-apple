import Foundation

@MainActor extension RemoteClient {
    func plannerList(initiatorSessionRef: String? = nil, sessionRefs: [String] = []) async throws -> [PlannerSummary] {
        var params: [String: Any] = [:]
        var refs: [String] = []
        if let initiatorSessionRef, !initiatorSessionRef.isEmpty {
            params["initiator_session_ref"] = initiatorSessionRef
            refs.append(initiatorSessionRef)
        }
        for ref in sessionRefs where !ref.isEmpty && !refs.contains(ref) {
            refs.append(ref)
        }
        if !refs.isEmpty {
            params["session_refs"] = refs
        }
        let response = try await call(
            WireProtocol.mPlannerList,
            params: params,
            as: PlannerListResponse.self
        )
        return response.plans
    }

    func plannerGetSnapshotJSON(planId: String) async throws -> String {
        let payload = try await call(
            WireProtocol.mPlannerGet,
            params: ["plan_id": planId]
        )
        guard JSONSerialization.isValidJSONObject(payload) else {
            throw ConnectionError.invalidResponse
        }
        let data = try JSONSerialization.data(withJSONObject: payload, options: [])
        guard let text = String(data: data, encoding: .utf8) else {
            throw ConnectionError.invalidResponse
        }
        return text
    }

    func plannerRun(
        planId: String,
        parallel: Int = 2,
        maxRetries: Int = 2,
        worktree: Bool = true
    ) async throws -> PlannerActionResponse {
        try await call(
            WireProtocol.mPlannerRun,
            params: [
                "plan_id": planId,
                "parallel": parallel,
                "max_retries": maxRetries,
                "worktree": worktree,
            ],
            as: PlannerActionResponse.self
        )
    }

    func plannerAbort(planId: String) async throws -> PlannerActionResponse {
        try await call(
            WireProtocol.mPlannerAbort,
            params: ["plan_id": planId],
            as: PlannerActionResponse.self
        )
    }

    func plannerRerun(planId: String, nodeId: String, resetSession: Bool = false) async throws -> PlannerActionResponse {
        try await call(
            WireProtocol.mPlannerRerun,
            params: [
                "plan_id": planId,
                "node_id": nodeId,
                "reset_session": resetSession,
            ],
            as: PlannerActionResponse.self
        )
    }

    func plannerGateApprove(planId: String, nodeId: String, note: String? = nil) async throws -> PlannerActionResponse {
        var params: [String: Any] = [
            "plan_id": planId,
            "node_id": nodeId,
            "run_now": true,
        ]
        if let note, !note.isEmpty {
            params["note"] = note
        }
        return try await call(
            WireProtocol.mPlannerGateApprove,
            params: params,
            as: PlannerActionResponse.self
        )
    }

    func plannerGateReject(planId: String, nodeId: String, note: String) async throws -> PlannerActionResponse {
        try await call(
            WireProtocol.mPlannerGateReject,
            params: [
                "plan_id": planId,
                "node_id": nodeId,
                "note": note,
                "run_now": true,
            ],
            as: PlannerActionResponse.self
        )
    }

    func sessionGet(key: String) async throws -> SessionSummary {
        try await call(
            WireProtocol.mSessionGet,
            params: ["key": key],
            as: SessionSummary.self
        )
    }
}

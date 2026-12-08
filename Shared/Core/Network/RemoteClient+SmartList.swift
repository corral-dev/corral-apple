import Foundation

@MainActor extension RemoteClient {
    func smartlistSnapshot(ttlHours: Double? = nil) async throws -> SmartListSnapshot {
        var params: [String: Any] = [:]
        if let ttlHours, ttlHours > 0 { params["ttl_hours"] = ttlHours }
        return try await call(WireProtocol.mSmartlistSnapshot, params: params, as: SmartListSnapshot.self)
    }

    func smartlistWatch(ttlHours: Double? = nil) async throws -> SmartListSnapshot {
        var params: [String: Any] = [:]
        if let ttlHours, ttlHours > 0 { params["ttl_hours"] = ttlHours }
        return try await call(WireProtocol.mSmartlistWatch, params: params, as: SmartListSnapshot.self)
    }

    func smartlistUnwatch() async throws {
        _ = try await call(WireProtocol.mSmartlistUnwatch, params: [:])
    }

    func smartlistRefresh(
        force: Bool = false,
        consolidate: Bool = false,
        async: Bool = true
    ) async throws -> SmartListRefreshResponse {
        try await call(
            WireProtocol.mSmartlistRefresh,
            params: ["force": force, "consolidate": consolidate, "async": async],
            as: SmartListRefreshResponse.self
        )
    }
}

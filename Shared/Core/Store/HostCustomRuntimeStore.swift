import Foundation
import Observation

@MainActor
@Observable
final class HostCustomRuntimeStore {
    enum LoadState: Equatable {
        case loading
        case loaded
        case hostUnsupported
        case failed(String)
    }

    typealias RPCCall = @MainActor (RemoteClient, String, [String: Any]) async throws -> Any

    private(set) var state: LoadState = .loading
    private(set) var customRuntimes: [CustomRuntimeItem] = []
    private(set) var baseRuntimes: [RuntimeEntry] = []
    private(set) var modelsByRuntime: [String: [RuntimeModelChoice]] = [:]
    private(set) var isRefreshing = false
    private(set) var isMutating = false
    private(set) var actionError: String?

    @ObservationIgnored private weak var client: RemoteClient?
    @ObservationIgnored private var hostID: String?
    @ObservationIgnored private var access: String?
    @ObservationIgnored private var attachmentGeneration: UInt64 = 0
    @ObservationIgnored private let rpcCall: RPCCall?

    init(rpcCall: RPCCall? = nil) {
        self.rpcCall = rpcCall
    }

    var isReadonlyPairing: Bool {
        guard let access else { return false }
        return access.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "readonly"
    }

    private func performCall(
        _ client: RemoteClient,
        method: String,
        params: [String: Any] = [:]
    ) async throws -> Any {
        if let rpcCall {
            return try await rpcCall(client, method, params)
        }
        return try await client.call(method, params: params)
    }

    func attach(client: RemoteClient?, hostID: String, access: String? = nil) {
        let changed = self.client !== client || self.hostID != hostID
        self.client = client
        self.hostID = hostID
        self.access = access
        if changed {
            attachmentGeneration &+= 1
            isRefreshing = false
            isMutating = false
            state = .loading
            customRuntimes = []
            baseRuntimes = []
            modelsByRuntime = [:]
            actionError = nil
        }
    }

    func refresh() async {
        guard let client else {
            state = .failed(String(localized: "error.not_connected"))
            return
        }
        guard client.hostCapabilities.customRuntimes else {
            state = .hostUnsupported
            return
        }
        guard !isRefreshing else { return }
        let generation = attachmentGeneration
        isRefreshing = true
        actionError = nil
        defer {
            if attachmentGeneration == generation {
                isRefreshing = false
            }
        }
        do {
            let payload = try await performCall(client, method: WireProtocol.mCustomRuntimesList)
            let decoded = try RemoteJSONDecoder.decode(CustomRuntimeListResponse.self, from: payload)
            guard attachmentGeneration == generation else { return }
            customRuntimes = decoded.customRuntimes
            baseRuntimes = decoded.baseRuntimes.filter(\.isInstalled)
            state = .loaded
        } catch let err as RemoteCallError {
            guard attachmentGeneration == generation else { return }
            if err.code == WireProtocol.eNotFound {
                state = .hostUnsupported
            } else if case .loaded = state {
                actionError = err.message
            } else {
                state = .failed(err.message)
            }
        } catch {
            guard attachmentGeneration == generation else { return }
            if case .loaded = state {
                actionError = error.localizedDescription
            } else {
                state = .failed(error.localizedDescription)
            }
        }
    }

    func loadModels(for baseRuntime: String) async -> [RuntimeModelChoice] {
        let key = baseRuntime.lowercased()
        if let cached = modelsByRuntime[key], !cached.isEmpty {
            return cached
        }
        guard let client, client.hostCapabilities.customRuntimes else { return [] }
        let generation = attachmentGeneration
        do {
            let payload = try await performCall(
                client,
                method: WireProtocol.mRuntimeModels,
                params: ["runtime": key, "refresh": true]
            )
            let decoded = try RemoteJSONDecoder.decode(RuntimeModelsResponse.self, from: payload)
            guard attachmentGeneration == generation else { return [] }
            modelsByRuntime[key] = decoded.models
            return decoded.models
        } catch {
            return []
        }
    }

    @discardableResult
    func save(_ item: CustomRuntimeItem) async -> String? {
        guard let client else { return String(localized: "error.not_connected") }
        guard !isMutating else { return nil }
        let generation = attachmentGeneration
        isMutating = true
        actionError = nil
        defer {
            if attachmentGeneration == generation {
                isMutating = false
            }
        }
        var params: [String: Any] = [
            "id": item.id,
            "base_runtime": item.baseRuntime,
            "model": item.model,
            "extra_args": item.extraArgs,
            "enabled": item.enabled,
        ]
        if let name = item.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            params["name"] = name
        }
        if let effort = item.effort?.trimmingCharacters(in: .whitespacesAndNewlines), !effort.isEmpty {
            params["effort"] = effort
        }
        do {
            let payload = try await performCall(
                client,
                method: WireProtocol.mCustomRuntimesSet,
                params: params
            )
            let decoded = try RemoteJSONDecoder.decode(CustomRuntimeMutationResponse.self, from: payload)
            guard attachmentGeneration == generation else { return nil }
            customRuntimes = decoded.customRuntimes
            state = .loaded
            return nil
        } catch let err as RemoteCallError {
            guard attachmentGeneration == generation else { return nil }
            return err.message
        } catch {
            guard attachmentGeneration == generation else { return nil }
            return error.localizedDescription
        }
    }

    func remove(id: String) async {
        guard let client, !isMutating else { return }
        let generation = attachmentGeneration
        isMutating = true
        actionError = nil
        defer {
            if attachmentGeneration == generation {
                isMutating = false
            }
        }
        do {
            let payload = try await performCall(
                client,
                method: WireProtocol.mCustomRuntimesRemove,
                params: ["id": id]
            )
            let decoded = try RemoteJSONDecoder.decode(CustomRuntimeMutationResponse.self, from: payload)
            guard attachmentGeneration == generation else { return }
            customRuntimes = decoded.customRuntimes
        } catch let err as RemoteCallError {
            guard attachmentGeneration == generation else { return }
            actionError = err.message
        } catch {
            guard attachmentGeneration == generation else { return }
            actionError = error.localizedDescription
        }
    }
}

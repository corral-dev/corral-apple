import Foundation
import Observation

/// Lightweight client store for Coco's daemon-owned personal memory (`coco.memory.*`).
@MainActor
@Observable
final class CocoMemoryStore {
    private(set) var memories: [CocoMemoryRecord] = []
    private(set) var isLoading = false
    private(set) var isSaving = false
    private(set) var errorMessage: String?
    private(set) var hasLoadedOnce = false

    func load(client: RemoteClient?, query: String = "") async {
        guard let client, client.state == .ready else {
            if !hasLoadedOnce {
                errorMessage = String(localized: "error.not_connected")
            }
            return
        }
        isLoading = true
        defer { isLoading = false }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if trimmed.isEmpty {
                let response = try await client.call(
                    WireProtocol.mCocoMemoryList,
                    params: ["limit": 200],
                    as: CocoMemoryListResponse.self
                )
                memories = response.memories
            } else {
                let response = try await client.call(
                    WireProtocol.mCocoMemorySearch,
                    params: ["query": trimmed, "limit": 50],
                    as: CocoMemorySearchResponse.self
                )
                memories = response.memories
            }
            errorMessage = nil
            hasLoadedOnce = true
        } catch let error as RemoteCallError {
            errorMessage = error.message
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    func upsert(
        client: RemoteClient?,
        id: String? = nil,
        kind: CocoMemoryKind,
        pinned: Bool,
        content: String,
        tags: [String] = []
    ) async -> Bool {
        guard let client, client.state == .ready else {
            errorMessage = String(localized: "error.not_connected")
            return false
        }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        isSaving = true
        defer { isSaving = false }
        var params: [String: Any] = [
            "kind": kind.rawValue,
            "pinned": pinned,
            "content": trimmed,
            "tags": tags,
        ]
        if let id, !id.isEmpty {
            params["id"] = id
        }
        do {
            let response = try await client.call(
                WireProtocol.mCocoMemoryUpsert,
                params: params,
                as: CocoMemoryUpsertResponse.self
            )
            let updated = response.memory
            if let index = memories.firstIndex(where: { $0.id == updated.id }) {
                memories[index] = updated
            } else {
                memories.insert(updated, at: 0)
            }
            memories.sort { lhs, rhs in
                if lhs.pinned != rhs.pinned { return lhs.pinned && !rhs.pinned }
                return lhs.updatedAt > rhs.updatedAt
            }
            errorMessage = nil
            return true
        } catch let error as RemoteCallError {
            errorMessage = error.message
            return false
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func togglePin(_ record: CocoMemoryRecord, client: RemoteClient?) async -> Bool {
        await upsert(
            client: client,
            id: record.id,
            kind: record.kind,
            pinned: !record.pinned,
            content: record.content,
            tags: record.tags
        )
    }

    @discardableResult
    func delete(id: String, client: RemoteClient?) async -> Bool {
        guard let client, client.state == .ready else {
            errorMessage = String(localized: "error.not_connected")
            return false
        }
        isSaving = true
        defer { isSaving = false }
        do {
            let response = try await client.call(
                WireProtocol.mCocoMemoryDelete,
                params: ["id": id],
                as: CocoMemoryDeleteResponse.self
            )
            if response.deleted {
                memories.removeAll { $0.id == id }
            }
            errorMessage = nil
            return response.deleted
        } catch let error as RemoteCallError {
            errorMessage = error.message
            return false
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    var groupedMemories: [(kind: CocoMemoryKind, items: [CocoMemoryRecord])] {
        let grouped = Dictionary(grouping: memories, by: \.kind)
        return CocoMemoryKind.allCases
            .sorted { $0.displayOrder < $1.displayOrder }
            .compactMap { kind in
                guard let items = grouped[kind], !items.isEmpty else { return nil }
                return (kind: kind, items: items)
            }
    }
}

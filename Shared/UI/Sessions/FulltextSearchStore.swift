import Foundation
import Observation

/// Owns one full-text search surface's requests (Mac ⌘F panel, iPhone list
/// search), including pagination, failures and loading cleanup.
@MainActor
@Observable
final class FulltextSearchStore {
    static let pageSize = 40

    private(set) var result: FulltextSearchResponse?
    private(set) var isSearching = false
    private(set) var isLoadingMore = false
    private(set) var errorMessage: String?
    private(set) var loadMoreError: String?
    /// The host predates `search.fulltext`; callers keep their older search.
    private(set) var isUnsupported = false
    /// Set when an older host ignores `offset` and returns duplicate items on page 2+.
    private(set) var paginationUnsupported = false
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private weak var resultClient: RemoteClient?
    @ObservationIgnored private var resultQuery = ""
    @ObservationIgnored private var resultRuntimes: [String] = []

    var hasMore: Bool {
        guard let result, !paginationUnsupported else { return false }
        if let serverHasMore = result.hasMore {
            return serverHasMore && result.matches.count < result.total
        }
        return result.matches.count < result.total
    }

    var remainingCount: Int {
        guard let result else { return 0 }
        return max(0, result.total - result.matches.count)
    }

    /// Feedback starts with the edit, before the debounce timer fires.
    func prepare(_ text: String, runtimes: [String] = [], client: RemoteClient?) {
        generation = UUID()
        errorMessage = nil
        loadMoreError = nil
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedRuntimes = runtimes.sorted()
        if !trimmed.isEmpty,
           trimmed == resultQuery,
           normalizedRuntimes == resultRuntimes,
           resultClient === client,
           result != nil {
            isSearching = false
            isLoadingMore = false
            return
        }
        result = nil
        isLoadingMore = false
        paginationUnsupported = false
        isSearching = !trimmed.isEmpty && !(isUnsupported && resultClient === client)
    }

    func invalidate() {
        generation = UUID()
        isUnsupported = false
        paginationUnsupported = false
        result = nil
        errorMessage = nil
        loadMoreError = nil
        isSearching = false
        isLoadingMore = false
        resultClient = nil
        resultQuery = ""
        resultRuntimes = []
    }

    /// Closing a search surface cancels work, not the accepted search context.
    func cancelPending() {
        generation = UUID()
        isSearching = false
        isLoadingMore = false
    }

    func search(
        _ text: String,
        runtimes: [String] = [],
        client: RemoteClient?,
        isCurrentClient: (RemoteClient) -> Bool
    ) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedRuntimes = runtimes.sorted()
        if trimmed == resultQuery,
           normalizedRuntimes == resultRuntimes,
           resultClient === client,
           result != nil,
           !Task.isCancelled {
            return
        }
        prepare(text, runtimes: normalizedRuntimes, client: client)
        let mine = generation
        guard !trimmed.isEmpty, !Task.isCancelled else { return }
        if isUnsupported, resultClient === client { return }
        guard let client else {
            errorMessage = String(localized: String.LocalizationValue("error.not_connected"))
            isSearching = false
            return
        }
        isSearching = true
        defer {
            if generation == mine { isSearching = false }
        }
        var params: [String: Any] = ["q": trimmed, "top": Self.pageSize, "offset": 0]
        if !normalizedRuntimes.isEmpty {
            params["runtimes"] = normalizedRuntimes
        }
        for attempt in 0..<3 {
            do {
                let response = try await client.call(
                    WireProtocol.mSearchFulltext, params: params, as: FulltextSearchResponse.self
                )
                guard generation == mine, !Task.isCancelled, isCurrentClient(client) else { return }
                result = response
                resultQuery = trimmed
                resultRuntimes = normalizedRuntimes
                resultClient = client
                paginationUnsupported = false
                loadMoreError = nil
                return
            } catch {
                guard generation == mine, !Task.isCancelled, isCurrentClient(client) else { return }
                if let remote = error as? RemoteCallError, remote.code == WireProtocol.eUsage {
                    // Hosts before CLI 0.24.255 answer unknown methods with usage_error.
                    isUnsupported = true
                    resultClient = client
                    return
                }
                if attempt == 2 {
                    errorMessage = SessionActionsMenu.failureMessage(for: error)
                    return
                }
                // Search is read-only. A ready connection can still be attaching
                // its data plane, or recovering between the query and its reply.
                do { try await Task.sleep(for: .milliseconds(200 * (attempt + 1))) }
                catch { return }
                guard generation == mine, !Task.isCancelled, isCurrentClient(client) else { return }
            }
        }
    }

    /// Appends the next page of full-text matches using `offset` pagination.
    func loadMore(
        client: RemoteClient?,
        isCurrentClient: (RemoteClient) -> Bool
    ) async {
        guard !isSearching,
              !isLoadingMore,
              hasMore,
              !resultQuery.isEmpty,
              let client,
              resultClient === client,
              let current = result else {
            return
        }
        let mine = generation
        let query = resultQuery
        let runtimes = resultRuntimes
        let offset = current.matches.count
        isLoadingMore = true
        loadMoreError = nil
        defer {
            if generation == mine { isLoadingMore = false }
        }
        var params: [String: Any] = ["q": query, "top": Self.pageSize, "offset": offset]
        if !runtimes.isEmpty {
            params["runtimes"] = runtimes
        }
        for attempt in 0..<2 {
            do {
                let response = try await client.call(
                    WireProtocol.mSearchFulltext, params: params, as: FulltextSearchResponse.self
                )
                guard generation == mine, !Task.isCancelled, isCurrentClient(client), var latest = result else {
                    return
                }
                let existingKeys = Set(latest.matches.map(\.key))
                let newMatches = response.matches.filter { !existingKeys.contains($0.key) }
                if newMatches.isEmpty {
                    if response.hasMore == false || offset + response.matches.count >= response.total {
                        latest.hasMore = false
                        latest.total = latest.matches.count
                        result = latest
                    } else {
                        // Legacy host ignored `offset` and returned duplicate items.
                        paginationUnsupported = true
                    }
                    return
                }
                latest.matches.append(contentsOf: newMatches)
                latest.total = max(response.total, latest.matches.count)
                latest.offset = response.offset
                latest.hasMore = response.hasMore
                result = latest
                loadMoreError = nil
                return
            } catch {
                guard generation == mine, !Task.isCancelled, isCurrentClient(client) else { return }
                if attempt == 1 {
                    loadMoreError = SessionActionsMenu.failureMessage(for: error)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(250)) }
                catch { return }
                guard generation == mine, !Task.isCancelled, isCurrentClient(client) else { return }
            }
        }
    }
}

/// Resolves a full-text search hit to a concrete `ChatMessage.seq` for scrolling
/// across Mac, iPhone, and iPad: asks the host first (`session.locate_message`)
/// so deep history outside the loaded tail resolves in one round-trip, then falls
/// back to local matching over already-loaded messages.
enum FulltextSearchLocator {
    @MainActor
    static func locateMessageSeq(
        key: String,
        target: FulltextJumpTarget,
        client: RemoteClient?,
        loadedMessages: [RichMessage]
    ) async -> Int? {
        if let client {
            var params: [String: Any] = ["key": key]
            if let line = target.line {
                if !line.role.isEmpty { params["role"] = line.role }
                if !line.text.isEmpty { params["text"] = line.text }
                if let ts = line.ts { params["ts"] = ts }
            }
            let trimmedQuery = target.query.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedQuery.isEmpty { params["query"] = trimmedQuery }
            if let response = try? await client.call(
                WireProtocol.mSessionLocateMessage,
                params: params,
                as: LocateMessageResponse.self
            ), let seq = response.seq, seq > 0 {
                return seq
            }
        }
        return localMatchSeq(target: target, messages: loadedMessages)
    }

    static func localMatchSeq(target: FulltextJumpTarget, messages: [RichMessage]) -> Int? {
        let needle = (target.line?.text ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "…"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let keywords = target.query
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        let roleFilter = (target.line?.role ?? "").lowercased()
        let targetTS = target.line?.ts

        var bestSeq: Int?
        var bestTier = 0
        var bestDelta = Double.greatestFiniteMagnitude

        for message in messages.reversed() {
            if !roleFilter.isEmpty, message.role.lowercased() != roleFilter { continue }
            guard let body = message.chatBodyText, !body.isEmpty else { continue }
            let lowered = body.lowercased()
            var tier = 0
            if !needle.isEmpty, lowered.contains(needle) {
                tier = 3
            } else if !keywords.isEmpty {
                if keywords.allSatisfy({ lowered.contains($0) }) {
                    tier = 2
                } else if keywords.contains(where: { lowered.contains($0) }) {
                    tier = 1
                }
            }
            guard tier > 0 else { continue }
            let delta: Double
            if let targetTS, let msgTS = message.timestamp {
                delta = abs(msgTS - targetTS)
                if delta <= 2.0 { tier += 2 }
            } else {
                delta = Double.greatestFiniteMagnitude
            }
            if bestSeq == nil || tier > bestTier || (tier == bestTier && delta < bestDelta) {
                bestSeq = message.seq
                bestTier = tier
                bestDelta = delta
            }
        }
        return bestSeq
    }
}

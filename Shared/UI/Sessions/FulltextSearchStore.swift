import Foundation
import Observation

/// Owns one full-text search surface's requests (Mac ⌘F panel, iPhone list
/// search), including debounced search execution, pagination, failures and
/// guaranteed loading cleanup.
@MainActor
@Observable
final class FulltextSearchStore {
    static let pageSize = 40

    private struct QuerySignature: Hashable {
        let query: String
        let runtimes: [String]
        let clientID: ObjectIdentifier?
    }

    private struct CachedPage {
        let response: FulltextSearchResponse
        let storedAt: ContinuousClock.Instant
    }

    private static let maxCachedQueries = 16
    private static let cacheTTL: Duration = .seconds(30)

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
    @ObservationIgnored private var inFlightSignature: QuerySignature?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var loadMoreTask: Task<Void, Never>?
    @ObservationIgnored private var recentCache: [QuerySignature: CachedPage] = [:]
    @ObservationIgnored private var recentCacheOrder: [QuerySignature] = []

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

    private func matchesCachedResult(trimmed: String, normalizedRuntimes: [String], client: RemoteClient?, allowEmptyRuntimesWildcard: Bool = false) -> Bool {
        guard !trimmed.isEmpty,
              result != nil,
              trimmed == resultQuery,
              resultClient === client else {
            return false
        }
        if normalizedRuntimes == resultRuntimes { return true }
        return allowEmptyRuntimesWildcard && normalizedRuntimes.isEmpty
    }

    /// Single-owner search driver: reconciles the desired query/runtimes/connection
    /// state and guarantees `isSearching` is only ever true while a live search
    /// task is in flight.
    func sync(
        query text: String,
        runtimes: [String] = [],
        client: RemoteClient?,
        ready: Bool,
        debounce: Duration = .milliseconds(50),
        isCurrentClient: @escaping @MainActor (RemoteClient) -> Bool
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedRuntimes = runtimes.sorted()

        if trimmed.isEmpty {
            cancelPending()
            result = nil
            errorMessage = nil
            loadMoreError = nil
            paginationUnsupported = false
            resultClient = nil
            resultQuery = ""
            resultRuntimes = []
            return
        }

        guard ready, let client else {
            cancelPending()
            if resultClient !== client {
                result = nil
                resultClient = nil
                resultQuery = ""
                resultRuntimes = []
            }
            errorMessage = nil
            loadMoreError = nil
            return
        }

        if isUnsupported, resultClient === client {
            cancelPending()
            return
        }

        if matchesCachedResult(trimmed: trimmed, normalizedRuntimes: normalizedRuntimes, client: client) {
            searchTask?.cancel()
            searchTask = nil
            inFlightSignature = nil
            isSearching = false
            errorMessage = nil
            return
        }

        let signature = QuerySignature(
            query: trimmed,
            runtimes: normalizedRuntimes,
            clientID: ObjectIdentifier(client)
        )
        if let cached = cachedResponse(for: signature) {
            searchTask?.cancel()
            searchTask = nil
            loadMoreTask?.cancel()
            loadMoreTask = nil
            inFlightSignature = nil
            generation = UUID()
            result = cached
            resultQuery = trimmed
            resultRuntimes = normalizedRuntimes
            resultClient = client
            errorMessage = nil
            loadMoreError = nil
            paginationUnsupported = false
            isSearching = false
            isLoadingMore = false
            return
        }
        if inFlightSignature == signature, searchTask != nil {
            return
        }

        searchTask?.cancel()
        loadMoreTask?.cancel()
        loadMoreTask = nil
        generation = UUID()
        let mine = generation
        result = nil
        errorMessage = nil
        loadMoreError = nil
        paginationUnsupported = false
        isLoadingMore = false
        isSearching = true
        inFlightSignature = signature

        searchTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.generation == mine {
                    self.isSearching = false
                    self.inFlightSignature = nil
                    self.searchTask = nil
                }
            }
            if debounce > .zero {
                do { try await Task.sleep(for: debounce) }
                catch { return }
            }
            guard self.generation == mine, !Task.isCancelled, isCurrentClient(client) else { return }
            await self.performSearchRPC(
                trimmed: trimmed,
                normalizedRuntimes: normalizedRuntimes,
                client: client,
                generation: mine,
                isCurrentClient: isCurrentClient
            )
        }
    }

    func retry(
        query text: String,
        runtimes: [String] = [],
        client: RemoteClient?,
        ready: Bool,
        isCurrentClient: @escaping @MainActor (RemoteClient) -> Bool
    ) {
        invalidate()
        sync(
            query: text,
            runtimes: runtimes,
            client: client,
            ready: ready,
            debounce: .zero,
            isCurrentClient: isCurrentClient
        )
    }

    func requestLoadMore(
        client: RemoteClient?,
        force: Bool = false,
        isCurrentClient: @escaping @MainActor (RemoteClient) -> Bool
    ) {
        guard !isSearching, !isLoadingMore, hasMore else { return }
        if !force, loadMoreError != nil || loadMoreTask != nil { return }
        loadMoreTask?.cancel()
        loadMoreTask = Task { [weak self] in
            guard let self else { return }
            defer { self.loadMoreTask = nil }
            await self.loadMore(client: client, isCurrentClient: isCurrentClient)
        }
    }

    /// Feedback starts with the edit, before the debounce timer fires.
    /// Kept for callers driving `.task(id:)` directly (iOS list search and tests).
    func prepare(_ text: String, runtimes: [String] = [], client: RemoteClient?) {
        searchTask?.cancel()
        searchTask = nil
        loadMoreTask?.cancel()
        loadMoreTask = nil
        inFlightSignature = nil
        generation = UUID()
        errorMessage = nil
        loadMoreError = nil
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedRuntimes = runtimes.sorted()
        if matchesCachedResult(
            trimmed: trimmed,
            normalizedRuntimes: normalizedRuntimes,
            client: client,
            allowEmptyRuntimesWildcard: true
        ) {
            isSearching = false
            isLoadingMore = false
            return
        }
        result = nil
        isLoadingMore = false
        paginationUnsupported = false
        isSearching = !trimmed.isEmpty && client != nil && !(isUnsupported && resultClient === client)
    }

    func invalidate() {
        searchTask?.cancel()
        searchTask = nil
        loadMoreTask?.cancel()
        loadMoreTask = nil
        inFlightSignature = nil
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
        recentCache.removeAll()
        recentCacheOrder.removeAll()
    }

    private func cachedResponse(for signature: QuerySignature) -> FulltextSearchResponse? {
        guard let entry = recentCache[signature] else { return nil }
        if ContinuousClock.now - entry.storedAt > Self.cacheTTL {
            recentCache.removeValue(forKey: signature)
            recentCacheOrder.removeAll { $0 == signature }
            return nil
        }
        return entry.response
    }

    private func storeCachedResponse(_ response: FulltextSearchResponse, for signature: QuerySignature) {
        recentCache[signature] = CachedPage(response: response, storedAt: ContinuousClock.now)
        recentCacheOrder.removeAll { $0 == signature }
        recentCacheOrder.append(signature)
        while recentCacheOrder.count > Self.maxCachedQueries {
            let evicted = recentCacheOrder.removeFirst()
            recentCache.removeValue(forKey: evicted)
        }
    }

    /// Closing a search surface cancels work, not the accepted search context.
    func cancelPending() {
        searchTask?.cancel()
        searchTask = nil
        loadMoreTask?.cancel()
        loadMoreTask = nil
        inFlightSignature = nil
        generation = UUID()
        isSearching = false
        isLoadingMore = false
    }

    #if DEBUG
    func seedResultForTesting(
        _ response: FulltextSearchResponse,
        query: String,
        runtimes: [String],
        client: RemoteClient
    ) {
        result = response
        resultQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        resultRuntimes = runtimes.sorted()
        resultClient = client
        isSearching = false
        errorMessage = nil
    }
    #endif

    func search(
        _ text: String,
        runtimes: [String] = [],
        client: RemoteClient?,
        isCurrentClient: (RemoteClient) -> Bool
    ) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedRuntimes = runtimes.sorted()
        if matchesCachedResult(trimmed: trimmed, normalizedRuntimes: normalizedRuntimes, client: client),
           !Task.isCancelled {
            isSearching = false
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
        await performSearchRPC(
            trimmed: trimmed,
            normalizedRuntimes: normalizedRuntimes,
            client: client,
            generation: mine,
            isCurrentClient: isCurrentClient
        )
    }

    private func performSearchRPC(
        trimmed: String,
        normalizedRuntimes: [String],
        client: RemoteClient,
        generation mine: UUID,
        isCurrentClient: (RemoteClient) -> Bool
    ) async {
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
                storeCachedResponse(
                    response,
                    for: QuerySignature(
                        query: trimmed,
                        runtimes: normalizedRuntimes,
                        clientID: ObjectIdentifier(client)
                    )
                )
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

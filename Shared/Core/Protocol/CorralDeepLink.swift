import Foundation

/// Unified router and builder for `corral://` application deep links:
/// - `corral://pair?v=2&...`
/// - `corral://session/<corral_id>[?host=<8-char>&view=chat|terminal&mode=split]`
/// - `corral://coco[?host=<8-char>]`
///
/// Navigation links (`session` / `coco`) are strictly read-only navigation actions;
/// they never trigger message sends, terminal input, or mutations.
nonisolated enum CorralDeepLink: Equatable, Sendable {
    /// Default host ID prefix length embedded in generated links (matches LAN
    /// `Corral-<8 chars>` service names and `corral-core::deep_link::HOST_PREFIX_LEN`).
    static let hostPrefixLength = 8
    /// Minimum accepted explicit `host` query prefix length.
    static let minimumHostPrefixLength = 4

    enum ViewMode: String, Equatable, Sendable {
        case chat
        case terminal
    }

    struct SessionTarget: Equatable, Sendable {
        let sessionRef: String
        let hostHint: String?
        let preferredView: ViewMode?
        let openInSplit: Bool

        init(
            sessionRef: String,
            hostHint: String? = nil,
            preferredView: ViewMode? = nil,
            openInSplit: Bool = false
        ) {
            self.sessionRef = sessionRef
            self.hostHint = hostHint
            self.preferredView = preferredView
            self.openInSplit = openInSplit
        }
    }

    enum ParseError: Error, Equatable, LocalizedError {
        case unsupportedScheme
        case unsupportedRoute
        case missingSessionRef

        var errorDescription: String? {
            switch self {
            case .unsupportedScheme, .unsupportedRoute, .missingSessionRef:
                String(localized: "deeplink.error.invalid")
            }
        }
    }

    enum HostResolution: Equatable, Sendable {
        case resolved(HostInfo)
        case noPairedHosts
        case hostNotFound(String)
        case ambiguousHost(String)
    }

    case pair(PairingPayload)
    case session(SessionTarget)
    case coco(hostHint: String?)

    static func isCorralURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "corral"
    }

    static func hostPrefix(for hostID: String?) -> String? {
        let trimmed = (hostID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(hostPrefixLength)).lowercased()
    }

    /// Build a standard `corral://session/<corral_id>?host=<8-char>` link for a session.
    /// Returns an empty string for non-linkable sessions (such as `shell:` panes).
    static func sessionURLString(
        for session: SessionSummary,
        hostID: String?,
        view: ViewMode? = nil,
        split: Bool = false
    ) -> String {
        let cid = CorralID.forSession(session)
        guard !cid.isEmpty else { return "" }
        return sessionURLString(
            sessionRef: cid,
            hostID: hostID,
            view: view,
            split: split
        )
    }

    static func sessionURL(
        for session: SessionSummary,
        hostID: String?,
        view: ViewMode? = nil,
        split: Bool = false
    ) -> URL? {
        let raw = sessionURLString(for: session, hostID: hostID, view: view, split: split)
        return raw.isEmpty ? nil : URL(string: raw)
    }

    static func sessionURLString(
        sessionRef: String,
        hostID: String?,
        view: ViewMode? = nil,
        split: Bool = false
    ) -> String {
        let trimmed = sessionRef.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.lowercased().hasPrefix("shell:") else { return "" }

        if trimmed.caseInsensitiveCompare("coco:main") == .orderedSame
            || trimmed.caseInsensitiveCompare("coco") == .orderedSame {
            var components = URLComponents()
            components.scheme = "corral"
            components.host = "coco"
            if let prefix = hostPrefix(for: hostID) {
                components.queryItems = [URLQueryItem(name: "host", value: prefix)]
            }
            return components.string ?? ""
        }

        var components = URLComponents()
        components.scheme = "corral"
        components.host = "session"
        components.percentEncodedPath = "/" + encodePathSegment(trimmed)

        var items: [URLQueryItem] = []
        if let prefix = hostPrefix(for: hostID) {
            items.append(URLQueryItem(name: "host", value: prefix))
        }
        if let view {
            items.append(URLQueryItem(name: "view", value: view.rawValue))
        }
        if split {
            items.append(URLQueryItem(name: "mode", value: "split"))
        }
        if !items.isEmpty {
            components.queryItems = items
        }
        return components.string ?? ""
    }

    static func parse(url: URL) throws -> CorralDeepLink {
        guard isCorralURL(url) else {
            throw ParseError.unsupportedScheme
        }
        let route = (url.host ?? "").lowercased()
        if route == "pair" {
            return .pair(try PairingPayload.parse(url: url))
        }

        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let queryItems = components?.queryItems ?? []

        func queryValue(_ names: String...) -> String? {
            for name in names {
                if let raw = queryItems.first(where: { $0.name.lowercased() == name })?.value {
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                }
            }
            return nil
        }

        let hostHint = queryValue("host", "h")
        let preferredView = queryValue("view").flatMap { ViewMode(rawValue: $0.lowercased()) }
        let modeSplit = queryValue("mode")?.lowercased() == "split"
        let boolSplit = queryValue("split").map { ["1", "true", "yes"].contains($0.lowercased()) } ?? false
        let openInSplit = modeSplit || boolSplit

        if route == "coco" {
            return .coco(hostHint: hostHint)
        }

        guard route == "session" || route == "s" else {
            throw ParseError.unsupportedRoute
        }

        let rawPath = components?.path ?? url.path
        let trimmedPath = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let sessionRef = !trimmedPath.isEmpty ? trimmedPath : (queryValue("key", "id", "ref") ?? "")
        guard !sessionRef.isEmpty else {
            throw ParseError.missingSessionRef
        }

        return .session(SessionTarget(
            sessionRef: sessionRef,
            hostHint: hostHint,
            preferredView: preferredView,
            openInSplit: openInSplit
        ))
    }

    /// Resolve which paired host should handle a deep link.
    ///
    /// - When `hostHint` is present, matches exact `hostID` (case-insensitive) or a unique prefix.
    /// - When `hostHint` is omitted, checks the single paired host, then the selected host's
    ///   cached sessions, then a unique match across other paired hosts' caches, falling back
    ///   to the selected host (or first paired host) for remote `session.get` lookup.
    static func resolveHost(
        hostHint: String?,
        sessionRef: String?,
        hosts: [HostInfo],
        selectedHostID: String?,
        cachedSessionsForHost: (String) -> [SessionSummary]
    ) -> HostResolution {
        guard !hosts.isEmpty else { return .noPairedHosts }

        if let rawHint = hostHint?.trimmingCharacters(in: .whitespacesAndNewlines), !rawHint.isEmpty {
            let lowered = rawHint.lowercased()
            if let exact = hosts.first(where: { $0.hostID.lowercased() == lowered }) {
                return .resolved(exact)
            }
            guard lowered.count >= minimumHostPrefixLength else {
                return .hostNotFound(rawHint)
            }
            let prefixMatches = hosts.filter { $0.hostID.lowercased().hasPrefix(lowered) }
            if prefixMatches.count == 1, let only = prefixMatches.first {
                return .resolved(only)
            }
            if prefixMatches.count > 1 {
                return .ambiguousHost(rawHint)
            }
            return .hostNotFound(rawHint)
        }

        if hosts.count == 1, let only = hosts.first {
            return .resolved(only)
        }

        let selectedHost = selectedHostID.flatMap { id in
            hosts.first(where: { $0.hostID == id })
        }

        if let ref = sessionRef?.trimmingCharacters(in: .whitespacesAndNewlines), !ref.isEmpty {
            if let selectedHost,
               cachedSessionsForHost(selectedHost.hostID).contains(where: { matchesSession($0, ref: ref) }) {
                return .resolved(selectedHost)
            }
            let otherMatches = hosts.filter { host in
                host.hostID != selectedHost?.hostID
                    && cachedSessionsForHost(host.hostID).contains(where: { matchesSession($0, ref: ref) })
            }
            if otherMatches.count == 1, let matched = otherMatches.first {
                return .resolved(matched)
            }
        }

        return .resolved(selectedHost ?? hosts[0])
    }

    static func matchesSession(_ session: SessionSummary, ref: String) -> Bool {
        let trimmed = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if session.key == trimmed || session.key.caseInsensitiveCompare(trimmed) == .orderedSame {
            return true
        }
        return CorralID.matches(session, query: trimmed)
    }

    private static func encodePathSegment(_ input: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.~:")
        return input.addingPercentEncoding(withAllowedCharacters: allowed) ?? input
    }
}

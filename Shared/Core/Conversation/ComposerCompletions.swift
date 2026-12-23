import Foundation

// MARK: - Wire payloads

nonisolated struct ComposerSkillItem: Codable, Sendable, Equatable, Identifiable {
    let name: String
    let description: String

    var id: String { name }

    init(name: String, description: String = "") {
        self.name = name
        self.description = description
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = container.decodeFlexibleString(forKey: .name)
        description = container.decodeFlexibleString(forKey: .description)
    }
}

nonisolated struct SessionSkillsResponse: Codable, Sendable {
    let skills: [ComposerSkillItem]

    enum CodingKeys: String, CodingKey {
        case skills
    }

    init(skills: [ComposerSkillItem]) {
        self.skills = skills
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let wrapped = try? container.decodeIfPresent([FailableDecodable<ComposerSkillItem>].self, forKey: .skills) {
            skills = wrapped.compactMap(\.value).filter { !$0.name.isEmpty }
        } else {
            skills = []
        }
    }
}

nonisolated struct ComposerFileItem: Codable, Sendable, Equatable, Identifiable {
    let path: String
    let name: String
    let dir: String

    var id: String { path }

    init(path: String, name: String, dir: String = "") {
        self.path = path
        self.name = name
        self.dir = dir
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = container.decodeFlexibleString(forKey: .path)
        let decodedName = container.decodeFlexibleString(forKey: .name)
        name = decodedName.isEmpty ? (path.split(separator: "/").last.map(String.init) ?? path) : decodedName
        dir = container.decodeFlexibleString(forKey: .dir)
    }
}

nonisolated struct SessionFilesResponse: Codable, Sendable {
    let files: [ComposerFileItem]

    enum CodingKeys: String, CodingKey {
        case files
    }

    init(files: [ComposerFileItem]) {
        self.files = files
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let wrapped = try? container.decodeIfPresent([FailableDecodable<ComposerFileItem>].self, forKey: .files) {
            files = wrapped.compactMap(\.value).filter { !$0.path.isEmpty }
        } else {
            files = []
        }
    }
}

// MARK: - Completion trigger & replacement

nonisolated enum ComposerCompletionKind: Sendable, Equatable {
    case skill
    case file
}

nonisolated struct ComposerCompletionTrigger: Sendable, Equatable {
    let kind: ComposerCompletionKind
    /// Range in the composer text covering the trigger sigil and query token.
    let range: Range<String.Index>
    /// Query text after `/` or `@`.
    let query: String

    /// Inspect the trailing token at the end of `text`.
    /// `/` triggers only at start of input or after whitespace (and skips `/skill:` already inserted).
    /// `@` triggers at start of input or after whitespace (skipping email-like `a@b`).
    static func detect(in text: String) -> ComposerCompletionTrigger? {
        guard !text.isEmpty else { return nil }
        // Find start of trailing non-whitespace token.
        var tokenStart = text.endIndex
        while tokenStart > text.startIndex {
            let prev = text.index(before: tokenStart)
            if text[prev].isWhitespace {
                break
            }
            tokenStart = prev
        }
        guard tokenStart < text.endIndex else { return nil }
        let token = text[tokenStart..<text.endIndex]
        guard let first = token.first else { return nil }
        let afterSigil = text.index(after: tokenStart)
        let query = String(text[afterSigil..<text.endIndex])
        if first == "/" {
            // Once `/skill:<name>` is already inserted, stop popping the picker.
            if query.hasPrefix("skill:") { return nil }
            // Only valid skill-name characters keep the slash picker open.
            if query.contains("/") { return nil }
            return ComposerCompletionTrigger(kind: .skill, range: tokenStart..<text.endIndex, query: query)
        }
        if first == "@" {
            return ComposerCompletionTrigger(kind: .file, range: tokenStart..<text.endIndex, query: query)
        }
        return nil
    }

    func applying(in text: String, skillName: String) -> String {
        var updated = text
        updated.replaceSubrange(range, with: "/skill:\(skillName) ")
        return updated
    }

    func applying(in text: String, filePath: String) -> String {
        var updated = text
        updated.replaceSubrange(range, with: "@\(filePath) ")
        return updated
    }
}

// MARK: - Local skill filtering

nonisolated enum ComposerSkillFilter {
    static func filter(_ skills: [ComposerSkillItem], query: String, limit: Int = 8) -> [ComposerSkillItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cap = max(1, limit)
        if q.isEmpty {
            return Array(skills.prefix(cap))
        }
        let ranked: [(tier: Int, item: ComposerSkillItem)] = skills.compactMap { item in
            guard let tier = matchTier(name: item.name, description: item.description, query: q) else {
                return nil
            }
            return (tier, item)
        }
        let sorted = ranked.sorted { lhs, rhs in
            if lhs.tier != rhs.tier {
                return lhs.tier < rhs.tier
            }
            return lhs.item.name < rhs.item.name
        }
        return Array(sorted.prefix(cap).map(\.item))
    }

    static func matchTier(name: String, description: String, query: String) -> Int? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return 0 }
        let nameLower = name.lowercased()
        if nameLower == q { return 0 }
        if nameLower.hasPrefix(q) { return 1 }
        let segments = skillNameSegments(name)
        if segments.contains(q) { return 2 }
        if segments.contains(where: { $0.hasPrefix(q) }) { return 3 }
        if q.count >= 2 {
            let initials = segments.compactMap { $0.first.map(String.init) }.joined()
            if initials == q { return 4 }
            if initials.hasPrefix(q) { return 5 }
            if matchesMultiSegment(segments: segments, query: q) { return 6 }
        }
        if nameLower.contains(q) { return 7 }
        if description.lowercased().contains(q) { return 8 }
        return nil
    }

    private static func isAlnum(_ ch: Character) -> Bool {
        ch.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) }
    }

    private static func isLower(_ ch: Character) -> Bool {
        ch.unicodeScalars.allSatisfy { CharacterSet.lowercaseLetters.contains($0) }
    }

    private static func isUpper(_ ch: Character) -> Bool {
        ch.unicodeScalars.allSatisfy { CharacterSet.uppercaseLetters.contains($0) }
    }

    private static func skillNameSegments(_ name: String) -> [String] {
        var segments: [String] = []
        var current = ""
        var prevIsLower = false

        for ch in name {
            if !isAlnum(ch) {
                if !current.isEmpty {
                    segments.append(current)
                    current = ""
                }
                prevIsLower = false
                continue
            }
            if !current.isEmpty && prevIsLower && isUpper(ch) {
                segments.append(current)
                current = ""
            }
            current.append(String(ch).lowercased())
            prevIsLower = isLower(ch)
        }
        if !current.isEmpty {
            segments.append(current)
        }
        return segments
    }

    private static func matchesMultiSegment(segments: [String], query q: String) -> Bool {
        guard segments.count >= 2 else { return false }
        if q.contains(where: { !isAlnum($0) }) {
            let qTokens = q.split { !isAlnum($0) }.map(String.init).filter { !$0.isEmpty }
            guard qTokens.count >= 2 else { return false }
            var segIdx = 0
            for token in qTokens {
                var matched = false
                while segIdx < segments.count {
                    let candidate = segments[segIdx]
                    segIdx += 1
                    if candidate.hasPrefix(token) {
                        matched = true
                        break
                    }
                }
                if !matched { return false }
            }
            return true
        }

        let qChars = Array(q)
        guard qChars.count >= 2 else { return false }
        let segChars = segments.map(Array.init)
        let qStride = qChars.count + 1
        var visited = Array(repeating: false, count: (segChars.count + 1) * qStride * 3)

        func dfs(segIdx: Int, qIdx: Int, matchedSegs: Int) -> Bool {
            let m = min(matchedSegs, 2)
            if qIdx == qChars.count { return m >= 2 }
            if segIdx == segChars.count { return false }
            let visitIdx = (segIdx * qStride + qIdx) * 3 + m
            if visited[visitIdx] { return false }
            if dfs(segIdx: segIdx + 1, qIdx: qIdx, matchedSegs: m) { return true }
            let seg = segChars[segIdx]
            let maxTake = min(seg.count, qChars.count - qIdx)
            for take in 0..<maxTake {
                if seg[take] != qChars[qIdx + take] { break }
                if dfs(segIdx: segIdx + 1, qIdx: qIdx + take + 1, matchedSegs: min(m + 1, 2)) {
                    return true
                }
            }
            visited[visitIdx] = true
            return false
        }

        return dfs(segIdx: 0, qIdx: 0, matchedSegs: 0)
    }
}

// MARK: - Quiet model + reasoning effort formatting

nonisolated struct ComposerModelParts: Sendable, Equatable {
    let model: String
    let effort: String?
}

nonisolated enum ComposerModelFormatter {
    /// Structured parts so UI can style model and reasoning effort cleanly without dropping effort on iPhone.
    /// When a runtime `catalog` is provided, prefer the catalog's canonical label and suppress
    /// effort for models whose catalog entry declares no effort levels (e.g. `Orchestrator (Neon)`).
    static func parts(
        model: String?,
        reasoningLevel: String?,
        catalog: SessionModelsResponse? = nil
    ) -> ComposerModelParts? {
        if let catalog, let matched = catalog.matchingModelAndEffort(model) {
            let option = matched.model
            let displayModel = shortenModel(option.label)
            let rawEffort = reasoningLevel ?? matched.effort
            let effortKey = rawEffort.flatMap(normalizedEffortKey)
            let allowedEffort: String?
            if option.efforts.isEmpty {
                allowedEffort = nil
            } else if let effortKey,
                      option.efforts.contains(where: { $0.caseInsensitiveCompare(effortKey) == .orderedSame }) {
                allowedEffort = formatEffort(effortKey)
            } else {
                allowedEffort = nil
            }
            if let allowedEffort, !displayModel.localizedCaseInsensitiveContains(allowedEffort) {
                return ComposerModelParts(model: displayModel, effort: allowedEffort)
            }
            return ComposerModelParts(model: displayModel, effort: nil)
        }
        var cleanedModel = (model ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var embeddedEffort: String?
        // Always strip an effort embedded in the model string (`Gemini 4 Neon Medium`,
        // `claude-opus-5-5-high`); the explicit reasoning level wins when both exist.
        if let split = splitEmbeddedEffort(cleanedModel, lenient: false) {
            cleanedModel = split.base
            embeddedEffort = split.effort
        }
        let cleanedEffort = formatEffort(reasoningLevel) ?? formatEffort(embeddedEffort)
        guard !cleanedModel.isEmpty else {
            if let cleanedEffort {
                return ComposerModelParts(model: cleanedEffort, effort: nil)
            }
            return nil
        }
        let shortModel = shortenModel(cleanedModel)
        if let cleanedEffort, !shortModel.localizedCaseInsensitiveContains(cleanedEffort) {
            return ComposerModelParts(model: shortModel, effort: cleanedEffort)
        }
        return ComposerModelParts(model: shortModel, effort: nil)
    }

    /// Canonical lowercase effort key for a raw token, or nil when it is not an effort.
    static func normalizedEffortKey(_ raw: String) -> String? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "off", "none": return "off"
        case "minimal", "min": return "minimal"
        case "low": return "low"
        case "medium", "med": return "medium"
        case "high": return "high"
        case "xhigh", "extra_high", "extra-high": return "xhigh"
        case "max": return "max"
        case "ultra": return "ultra"
        default: return nil
        }
    }

    /// Efforts that never end a real model name, so they are safe to split after a
    /// space, hyphen or dot without a catalog (`gpt-5.1-codex-max` keeps its `max`).
    private static let unambiguousEffortKeys: Set<String> = ["minimal", "low", "medium", "high", "xhigh"]

    /// Splits an effort suffix embedded in a raw model string into `(base, effortKey)`:
    /// `model:effort`, `Model (Effort)`, `Model Effort`, `model-effort` and `model.effort`.
    /// `lenient` accepts every effort token after any separator; callers must then
    /// confirm the base against a catalog.
    static func splitEmbeddedEffort(_ value: String, lenient: Bool) -> (base: String, effort: String)? {
        func accept(_ base: Substring, _ token: Substring, strictSeparator: Bool) -> (base: String, effort: String)? {
            let trimmedBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedBase.isEmpty, let key = normalizedEffortKey(String(token)) else { return nil }
            if strictSeparator, !lenient, !unambiguousEffortKeys.contains(key) { return nil }
            return (trimmedBase, key)
        }
        if let colon = value.lastIndex(of: ":"),
           let split = accept(value[..<colon], value[value.index(after: colon)...], strictSeparator: false) {
            return split
        }
        if value.hasSuffix(")"), let open = value.lastIndex(of: "("),
           let split = accept(value[..<open], value[value.index(after: open)..<value.index(before: value.endIndex)], strictSeparator: false) {
            return split
        }
        let lower = value.lowercased()
        for suffix in ["-extra-high", "-extra_high", " extra high"] where lower.hasSuffix(suffix) {
            if let split = accept(value.dropLast(suffix.count), "xhigh", strictSeparator: true) { return split }
        }
        if let separator = value.lastIndex(where: { $0 == " " || $0 == "-" || $0 == "." }),
           let split = accept(value[..<separator], value[value.index(after: separator)...], strictSeparator: true) {
            return split
        }
        return nil
    }

    /// Format model + reasoning effort identically on macOS and iPhone (never drops effort).
    static func displayText(
        model: String?,
        reasoningLevel: String?,
        catalog: SessionModelsResponse? = nil
    ) -> String? {
        guard let p = parts(model: model, reasoningLevel: reasoningLevel, catalog: catalog) else { return nil }
        if let effort = p.effort {
            return "\(p.model) · \(effort)"
        }
        return p.model
    }

    static func shortenModel(_ raw: String) -> String {
        // Strip provider prefix like `anthropic/claude-opus-4-6` or `subswap-opencode-go/deepseek-v4.1-flash:max`.
        var base = raw
        if let slash = base.lastIndex(of: "/") {
            let suffix = base[base.index(after: slash)...]
            if !suffix.isEmpty { base = String(suffix) }
        }
        // Strip trailing `:effort` suffix if present (effort is shown separately or preserved).
        if let colon = base.lastIndex(of: ":") {
            let prefix = base[..<colon]
            if !prefix.isEmpty { base = String(prefix) }
        }
        // Already human-formatted names (e.g. `Gemini 4 Neon (Medium)`) stay intact.
        if base.contains(" ") { return base }
        let stripped = stripDateSuffix(base)
        let lower = stripped.lowercased()
        if lower.hasPrefix("claude-") {
            let rest = String(stripped.dropFirst("claude-".count))
            let parts = rest.split(separator: "-")
            if parts.count >= 2 {
                let family = parts[0].prefix(1).uppercased() + parts[0].dropFirst()
                let version = parts.dropFirst().joined(separator: ".")
                return "\(family) \(version)"
            }
        }
        if lower.hasPrefix("gpt-") {
            let rest = String(stripped.dropFirst("gpt-".count))
            let parts = rest.split(separator: "-")
            if let first = parts.first {
                let tail = parts.dropFirst().map(humanizeToken).joined(separator: " ")
                return tail.isEmpty ? "GPT-\(first)" : "GPT-\(first) \(tail)"
            }
        }
        if lower.hasPrefix("deepseek-") {
            let rest = String(stripped.dropFirst("deepseek-".count))
            let tokens = rest.split(separator: "-").map(humanizeToken)
            return ("DeepSeek " + tokens.joined(separator: " ")).trimmingCharacters(in: .whitespaces)
        }
        if lower.hasPrefix("grok-") {
            let rest = String(stripped.dropFirst("grok-".count))
            let tokens = rest.split(separator: "-").map(humanizeToken)
            return ("Grok " + tokens.joined(separator: " ")).trimmingCharacters(in: .whitespaces)
        }
        if lower.hasPrefix("gemini-") {
            let rest = String(stripped.dropFirst("gemini-".count))
            let tokens = rest.split(separator: "-").map(humanizeToken)
            return ("Gemini " + tokens.joined(separator: " ")).trimmingCharacters(in: .whitespaces)
        }
        return stripped
    }

    private static func humanizeToken(_ token: Substring) -> String {
        let s = String(token)
        guard !s.isEmpty else { return s }
        if s.first?.isNumber == true { return s }
        if s.lowercased() == "mini" { return "Mini" }
        if s.lowercased() == "pro" { return "Pro" }
        if s.lowercased() == "max" { return "Max" }
        if s.lowercased() == "fast" { return "Fast" }
        if s.lowercased() == "flash" { return "Flash" }
        if s.lowercased() == "codex" { return "Codex" }
        if s.lowercased().hasPrefix("v"), s.dropFirst().first?.isNumber == true {
            return "V" + s.dropFirst()
        }
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    private static func stripDateSuffix(_ s: String) -> String {
        guard let lastDash = s.lastIndex(of: "-") else { return s }
        let tail = s[s.index(after: lastDash)...]
        if tail.count == 8, tail.allSatisfy(\.isNumber) {
            return String(s[..<lastDash])
        }
        return s
    }

    static func formatEffort(_ raw: String?) -> String? {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        switch trimmed.lowercased() {
        case "off", "none": return "Off"
        case "minimal", "min": return "Min"
        case "low": return "Low"
        case "medium", "med": return "Medium"
        case "high": return "High"
        case "xhigh", "extra_high", "extra-high": return "XHigh"
        case "max": return "Max"
        default:
            return trimmed.prefix(1).uppercased() + trimmed.dropFirst()
        }
    }
}

// MARK: - Large text paste policy

nonisolated enum ComposerLargePastePolicy {
    static let byteThreshold = 8_192
    static let lineThreshold = 120

    static func shouldCollapse(_ text: String) -> Bool {
        if text.utf8.count >= byteThreshold { return true }
        var lines = 1
        for ch in text where ch == "\n" {
            lines += 1
            if lines >= lineThreshold { return true }
        }
        return false
    }

    static func nextFilename(existingNames: [String]) -> String {
        let used = Set(existingNames)
        var index = 1
        while used.contains("pasted-\(index).txt") {
            index += 1
        }
        return "pasted-\(index).txt"
    }
}

// MARK: - Model & reasoning effort switching wire payloads

nonisolated struct SessionModelOption: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let label: String
    let efforts: [String]
    let provider: String?
    let defaultEffort: String?

    enum CodingKeys: String, CodingKey {
        case id, label, efforts, provider
        case defaultEffort = "default_effort"
    }

    init(
        id: String,
        label: String,
        efforts: [String] = [],
        provider: String? = nil,
        defaultEffort: String? = nil
    ) {
        self.id = id
        self.label = label
        self.efforts = efforts
        self.provider = provider
        self.defaultEffort = defaultEffort
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.decodeFlexibleString(forKey: .id)
        let rawLabel = container.decodeFlexibleString(forKey: .label)
        label = rawLabel.isEmpty ? id : rawLabel
        efforts = (try? container.decodeIfPresent([String].self, forKey: .efforts)) ?? []
        provider = container.decodeFlexibleOptionalString(forKey: .provider)
        defaultEffort = container.decodeFlexibleOptionalString(forKey: .defaultEffort)
    }
}

nonisolated struct SessionModelsResponse: Codable, Sendable, Equatable {
    let runtime: String?
    let currentModel: String?
    let currentEffort: String?
    let canSwitchModel: Bool
    let canSwitchEffort: Bool
    let requiresIdle: Bool
    let models: [SessionModelOption]
    let efforts: [String]

    enum CodingKeys: String, CodingKey {
        case runtime
        case currentModel = "current_model"
        case currentEffort = "current_effort"
        case canSwitchModel = "can_switch_model"
        case canSwitchEffort = "can_switch_effort"
        case requiresIdle = "requires_idle"
        case models
        case efforts
    }

    init(
        runtime: String? = nil,
        currentModel: String? = nil,
        currentEffort: String? = nil,
        canSwitchModel: Bool = false,
        canSwitchEffort: Bool = false,
        requiresIdle: Bool = false,
        models: [SessionModelOption] = [],
        efforts: [String] = []
    ) {
        self.runtime = runtime
        self.currentModel = currentModel
        self.currentEffort = currentEffort
        self.canSwitchModel = canSwitchModel
        self.canSwitchEffort = canSwitchEffort
        self.requiresIdle = requiresIdle
        self.models = models
        self.efforts = efforts
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        runtime = container.decodeFlexibleOptionalString(forKey: .runtime)
        currentModel = container.decodeFlexibleOptionalString(forKey: .currentModel)
        currentEffort = container.decodeFlexibleOptionalString(forKey: .currentEffort)
        canSwitchModel = container.decodeFlexibleBool(forKey: .canSwitchModel)
        canSwitchEffort = container.decodeFlexibleBool(forKey: .canSwitchEffort)
        requiresIdle = container.decodeFlexibleBool(forKey: .requiresIdle)
        if let wrapped = try? container.decodeIfPresent([FailableDecodable<SessionModelOption>].self, forKey: .models) {
            models = wrapped.compactMap(\.value).filter { !$0.id.isEmpty }
        } else {
            models = []
        }
        efforts = (try? container.decodeIfPresent([String].self, forKey: .efforts)) ?? []
    }

    private static func normalizeEffortToken(_ raw: String) -> String? {
        ComposerModelFormatter.normalizedEffortKey(raw)
    }

    private func directMatch(_ value: String) -> SessionModelOption? {
        if let exact = models.first(where: { $0.id.caseInsensitiveCompare(value) == .orderedSame }) {
            return exact
        }
        // Provider-qualified identifiers are exact: identical labels can be
        // offered by different providers and must not select each other.
        guard !value.contains("/") else { return nil }
        let matches = models.filter {
            $0.id.lowercased().hasSuffix("/" + value.lowercased())
                || $0.label.caseInsensitiveCompare(value) == .orderedSame
        }
        return matches.count == 1 ? matches[0] : nil
    }

    /// Splits effort-suffixed raw model strings (e.g. `gemini-4-neon-medium`,
    /// `Gemini 4 Neon (Medium)`, `Gemini 4 Neon Medium`, `provider/model:max`)
    /// into `(baseModel, normalizedEffort)`; callers confirm the base in the catalog.
    private static func splitEmbeddedEffort(_ value: String) -> (base: String, effort: String)? {
        ComposerModelFormatter.splitEmbeddedEffort(value, lenient: true)
    }

    func matchingModelAndEffort(_ modelID: String?) -> (model: SessionModelOption, effort: String?)? {
        guard let value = modelID?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        if let exact = directMatch(value) {
            return (exact, nil)
        }
        if let split = Self.splitEmbeddedEffort(value),
           let baseMatch = directMatch(split.base) {
            return (baseMatch, split.effort)
        }
        return nil
    }

    func matchingModel(_ modelID: String?) -> SessionModelOption? {
        matchingModelAndEffort(modelID)?.model
    }

    /// Resolves the active catalog model and normalized reasoning effort from
    /// raw session fields with fallback to the server-normalized catalog fields.
    func resolvedSelection(model rawModel: String?, effort rawEffort: String?) -> (model: SessionModelOption?, effort: String?) {
        let primary = matchingModelAndEffort(rawModel)
        let fallback = primary == nil ? matchingModelAndEffort(currentModel) : nil
        let matched = primary ?? fallback

        let cleanEffort: (String?) -> String? = { raw in
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return Self.normalizeEffortToken(trimmed) ?? trimmed.lowercased()
        }
        let explicitEffort = cleanEffort(rawEffort)
        let catalogEffort = cleanEffort(currentEffort)

        let resolvedEffort = explicitEffort
            ?? matched?.effort
            ?? catalogEffort
        return (matched?.model, resolvedEffort)
    }

    func isCurrentModel(_ option: SessionModelOption, currentModel: String? = nil) -> Bool {
        matchingModel(currentModel ?? self.currentModel)?.id == option.id
    }

    func effortsForModel(_ modelID: String?) -> [String] {
        if let matched = matchingModel(modelID) { return matched.efforts }
        return efforts
    }

    func defaultEffortForModel(_ modelID: String?) -> String? {
        matchingModel(modelID)?.defaultEffort
    }

    func withSelection(model: String?, effort: String?) -> SessionModelsResponse {
        let availableEfforts = matchingModel(model)?.efforts ?? efforts
        return SessionModelsResponse(
            currentModel: model, currentEffort: effort,
            canSwitchModel: canSwitchModel, canSwitchEffort: availableEfforts.count > 1,
            requiresIdle: requiresIdle, models: models, efforts: availableEfforts
        )
    }

    /// Runtime-reusable template: options and capabilities without any session's
    /// observed or desired selection.
    func strippedSelection() -> SessionModelsResponse {
        SessionModelsResponse(
            currentModel: nil, currentEffort: nil,
            canSwitchModel: canSwitchModel, canSwitchEffort: canSwitchEffort,
            requiresIdle: requiresIdle, models: models, efforts: efforts
        )
    }
}

nonisolated struct SessionSetModelResponse: Codable, Sendable, Equatable {
    let ok: Bool
    let model: String?
    let reasoningLevel: String?
    let applied: String?

    enum CodingKeys: String, CodingKey {
        case ok, model, applied
        case reasoningLevel = "reasoning_level"
    }

    init(ok: Bool, model: String? = nil, reasoningLevel: String? = nil, applied: String? = nil) {
        self.ok = ok
        self.model = model
        self.reasoningLevel = reasoningLevel
        self.applied = applied
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = container.decodeFlexibleBool(forKey: .ok)
        model = container.decodeFlexibleOptionalString(forKey: .model)
        reasoningLevel = container.decodeFlexibleOptionalString(forKey: .reasoningLevel)
        applied = container.decodeFlexibleOptionalString(forKey: .applied)
    }
}

nonisolated struct PendingModelSwitch: Codable, Sendable, Equatable {
    let model: String?
    let effort: String?
    let revision: Int
    let updatedAt: Double
}

/// Offline-first local store for per-(host, runtime) model catalogs and
/// per-(host, session) desired model/effort switches.
///
/// Catalogs hydrate brand-new and reopened sessions on frame 0 (even across cold
/// app launches or while offline). Pending switches survive disconnects, app
/// restarts, and busy-session turns until the host confirms convergence.
@MainActor
final class ModelPreferenceStore {
    static let shared = ModelPreferenceStore()

    private let defaults: UserDefaults
    private let catalogStorageKey: String
    private let pendingStorageKey: String
    private var catalogs: [String: SessionModelsResponse] = [:]
    private var pendingSwitches: [String: PendingModelSwitch] = [:]
    private var loadedCatalogs = false
    private var loadedPending = false

    init(
        defaults: UserDefaults = .standard,
        catalogStorageKey: String = "corral.model_catalog_cache.v1",
        pendingStorageKey: String = "corral.pending_model_switches.v1"
    ) {
        self.defaults = defaults
        self.catalogStorageKey = catalogStorageKey
        self.pendingStorageKey = pendingStorageKey
    }

    private func catalogKey(hostID: String, runtime: String) -> String? {
        let h = hostID.trimmingCharacters(in: .whitespacesAndNewlines)
        let rt = runtime.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !h.isEmpty, !rt.isEmpty else { return nil }
        return "\(h)::\(rt)"
    }

    private func sessionStorageKey(hostID: String, sessionKey: String) -> String? {
        let h = hostID.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = sessionKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty, !s.isEmpty else { return nil }
        return "\(h)::\(s)"
    }

    private func ensureCatalogsLoaded() {
        guard !loadedCatalogs else { return }
        loadedCatalogs = true
        guard let data = defaults.data(forKey: catalogStorageKey),
              let decoded = try? JSONDecoder().decode([String: SessionModelsResponse].self, from: data) else {
            return
        }
        let sanitized = decoded.mapValues { $0.strippedSelection() }
        catalogs = sanitized
        if sanitized != decoded { persistCatalogs() }
    }

    private func ensurePendingLoaded() {
        guard !loadedPending else { return }
        loadedPending = true
        guard let data = defaults.data(forKey: pendingStorageKey),
              let decoded = try? JSONDecoder().decode([String: PendingModelSwitch].self, from: data) else {
            return
        }
        pendingSwitches = decoded
    }

    private func persistCatalogs() {
        if let data = try? JSONEncoder().encode(catalogs) {
            defaults.set(data, forKey: catalogStorageKey)
        }
    }

    private func persistPending() {
        if pendingSwitches.isEmpty {
            defaults.removeObject(forKey: pendingStorageKey)
        } else if let data = try? JSONEncoder().encode(pendingSwitches) {
            defaults.set(data, forKey: pendingStorageKey)
        }
    }

    func loadCatalog(hostID: String, runtime: String) -> SessionModelsResponse? {
        ensureCatalogsLoaded()
        guard let key = catalogKey(hostID: hostID, runtime: runtime) else { return nil }
        return catalogs[key]?.strippedSelection()
    }

    func saveCatalog(_ catalog: SessionModelsResponse, hostID: String, runtime: String) {
        guard !catalog.models.isEmpty, let key = catalogKey(hostID: hostID, runtime: runtime) else { return }
        ensureCatalogsLoaded()
        let template = catalog.strippedSelection()
        guard catalogs[key] != template else { return }
        catalogs[key] = template
        persistCatalogs()
    }

    func pendingSwitch(hostID: String, sessionKey: String) -> PendingModelSwitch? {
        ensurePendingLoaded()
        guard let key = sessionStorageKey(hostID: hostID, sessionKey: sessionKey) else { return nil }
        return pendingSwitches[key]
    }

    @discardableResult
    func setPendingSwitch(
        hostID: String,
        sessionKey: String,
        model: String?,
        effort: String?
    ) -> PendingModelSwitch? {
        guard let key = sessionStorageKey(hostID: hostID, sessionKey: sessionKey) else { return nil }
        ensurePendingLoaded()
        let prev = pendingSwitches[key]
        let nextModel = model?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let nextEffort = effort?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let entry = PendingModelSwitch(
            model: nextModel,
            effort: nextEffort,
            revision: (prev?.revision ?? 0) + 1,
            updatedAt: Date().timeIntervalSince1970
        )
        pendingSwitches[key] = entry
        persistPending()
        return entry
    }

    func clearPendingSwitch(hostID: String, sessionKey: String, ifRevision expectedRevision: Int? = nil) {
        guard let key = sessionStorageKey(hostID: hostID, sessionKey: sessionKey) else { return }
        ensurePendingLoaded()
        if let expectedRevision, pendingSwitches[key]?.revision != expectedRevision {
            return
        }
        guard pendingSwitches.removeValue(forKey: key) != nil else { return }
        persistPending()
    }

    #if DEBUG
    func resetForTesting() {
        catalogs.removeAll()
        pendingSwitches.removeAll()
        loadedCatalogs = true
        loadedPending = true
        defaults.removeObject(forKey: catalogStorageKey)
        defaults.removeObject(forKey: pendingStorageKey)
    }
    #endif
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

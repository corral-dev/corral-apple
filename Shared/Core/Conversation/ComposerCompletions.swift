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
        var prefix: [ComposerSkillItem] = []
        var sub: [ComposerSkillItem] = []
        var desc: [ComposerSkillItem] = []
        for item in skills {
            let nameLower = item.name.lowercased()
            if nameLower.hasPrefix(q) {
                prefix.append(item)
            } else if nameLower.contains(q) {
                sub.append(item)
            } else if item.description.lowercased().contains(q) {
                desc.append(item)
            }
        }
        return Array((prefix + sub + desc).prefix(cap))
    }
}

// MARK: - Quiet model + reasoning effort formatting

nonisolated struct ComposerModelParts: Sendable, Equatable {
    let model: String
    let effort: String?
}

nonisolated enum ComposerModelFormatter {
    /// Structured parts so UI can style model and reasoning effort cleanly without dropping effort on iPhone.
    static func parts(model: String?, reasoningLevel: String?) -> ComposerModelParts? {
        var cleanedModel = (model ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var cleanedEffort = formatEffort(reasoningLevel)
        if cleanedEffort == nil, let split = splitTrailingEffort(cleanedModel) {
            cleanedModel = split.model
            cleanedEffort = split.effort
        }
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

    private static func splitTrailingEffort(_ raw: String) -> (model: String, effort: String)? {
        guard raw.hasSuffix(")"), let open = raw.lastIndex(of: "(") else { return nil }
        let inside = String(raw[raw.index(after: open)..<raw.index(before: raw.endIndex)])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = inside.lowercased()
        guard ["low", "medium", "high", "xhigh", "max", "minimal", "ultra"].contains(lower),
              let formatted = formatEffort(lower) else { return nil }
        let prefix = String(raw[..<open]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty else { return nil }
        return (prefix, formatted)
    }

    /// Format model + reasoning effort identically on macOS and iPhone (never drops effort).
    static func displayText(model: String?, reasoningLevel: String?) -> String? {
        guard let p = parts(model: model, reasoningLevel: reasoningLevel) else { return nil }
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

    init(id: String, label: String, efforts: [String] = [], provider: String? = nil) {
        self.id = id
        self.label = label
        self.efforts = efforts
        self.provider = provider
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.decodeFlexibleString(forKey: .id)
        let rawLabel = container.decodeFlexibleString(forKey: .label)
        label = rawLabel.isEmpty ? id : rawLabel
        efforts = (try? container.decodeIfPresent([String].self, forKey: .efforts)) ?? []
        provider = container.decodeFlexibleOptionalString(forKey: .provider)
    }
}

nonisolated struct SessionModelsResponse: Codable, Sendable, Equatable {
    let currentModel: String?
    let currentEffort: String?
    let canSwitchModel: Bool
    let canSwitchEffort: Bool
    let requiresIdle: Bool
    let models: [SessionModelOption]
    let efforts: [String]

    enum CodingKeys: String, CodingKey {
        case currentModel = "current_model"
        case currentEffort = "current_effort"
        case canSwitchModel = "can_switch_model"
        case canSwitchEffort = "can_switch_effort"
        case requiresIdle = "requires_idle"
        case models
        case efforts
    }

    init(
        currentModel: String? = nil,
        currentEffort: String? = nil,
        canSwitchModel: Bool = false,
        canSwitchEffort: Bool = false,
        requiresIdle: Bool = false,
        models: [SessionModelOption] = [],
        efforts: [String] = []
    ) {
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

    private func matchingModel(_ modelID: String?) -> SessionModelOption? {
        guard let value = modelID?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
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

    func isCurrentModel(_ option: SessionModelOption, currentModel: String? = nil) -> Bool {
        matchingModel(currentModel ?? self.currentModel)?.id == option.id
    }

    func effortsForModel(_ modelID: String?) -> [String] {
        if let matched = matchingModel(modelID) { return matched.efforts }
        return efforts
    }

    func withSelection(model: String?, effort: String?) -> SessionModelsResponse {
        let availableEfforts = matchingModel(model)?.efforts ?? efforts
        return SessionModelsResponse(
            currentModel: model, currentEffort: effort,
            canSwitchModel: canSwitchModel, canSwitchEffort: availableEfforts.count > 1,
            requiresIdle: requiresIdle, models: models, efforts: availableEfforts
        )
    }
}

nonisolated struct SessionSetModelResponse: Codable, Sendable, Equatable {
    let ok: Bool
    let model: String?
    let reasoningLevel: String?

    enum CodingKeys: String, CodingKey {
        case ok, model
        case reasoningLevel = "reasoning_level"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = container.decodeFlexibleBool(forKey: .ok)
        model = container.decodeFlexibleOptionalString(forKey: .model)
        reasoningLevel = container.decodeFlexibleOptionalString(forKey: .reasoningLevel)
    }
}

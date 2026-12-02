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

nonisolated enum ComposerModelFormatter {
    /// Format model + reasoning effort identically on macOS and iPhone (never drops effort).
    static func displayText(model: String?, reasoningLevel: String?) -> String? {
        let cleanedModel = (model ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedEffort = formatEffort(reasoningLevel)
        guard !cleanedModel.isEmpty else {
            return cleanedEffort
        }
        let shortModel = shortenModel(cleanedModel)
        if let cleanedEffort, !shortModel.localizedCaseInsensitiveContains(cleanedEffort) {
            return "\(shortModel) · \(cleanedEffort)"
        }
        return shortModel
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
        // Friendly compact labels for common Claude / GPT model IDs; leave human names untouched.
        if base.contains(" ") { return base }
        let lower = base.lowercased()
        if lower.hasPrefix("claude-") {
            let rest = String(base.dropFirst("claude-".count))
            // Drop trailing 8-digit date stamp like -20251001.
            let stripped = stripDateSuffix(rest)
            let parts = stripped.split(separator: "-")
            if parts.count >= 2 {
                let family = parts[0].prefix(1).uppercased() + parts[0].dropFirst()
                let version = parts.dropFirst().joined(separator: ".")
                return "\(family) \(version)"
            }
        }
        return base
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

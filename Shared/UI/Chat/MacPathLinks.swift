import Foundation
#if canImport(AppKit)
import AppKit
import UniformTypeIdentifiers
#elseif canImport(UIKit)
import UIKit
#endif

/// Path mentions and explicit Markdown file links in message text open on click
/// (owner decision 2026-11-27: files open directly with their default macOS
/// application via `NSWorkspace.shared.open(_:)`; folders open in Finder).
/// Covers absolute, `~/`, project-relative (resolved against the session
/// directory), and `file://` links with `:line[:column]` or `#Lline`/`#anchor`
/// suffixes. A path is linked only when it exists on this Mac, or when its
/// parent folder does (a deleted file still opens its folder); explicit
/// Markdown links win. iOS never gets these links (paths belong to the dev
/// machine).
enum MacPathLinks {
    private static let pathRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "(?<![\\w/.~:@-])(?:~?/[\\w\\-.+@=%,]+(?:/[\\w\\-.+@=%,]*)*|(?:\\.{1,2}/)?[\\w\\-.+@]+(?:/[\\w\\-.+@]+)+/?|[\\w\\-+@]+\\.[A-Za-z][A-Za-z0-9]{0,7})(?:(?::\\d+){1,2}|#L\\d+(?:-L?\\d+)?)?",
        options: []
    )
    private static let locationSuffix: NSRegularExpression? = try? NSRegularExpression(
        pattern: "(?:(?::\\d+){1,2}|#L\\d+(?:-L?\\d+)?)$", options: []
    )
    private static let spaceTokenCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-.+@=%,/"
    )

    static func apply(to mutable: NSMutableAttributedString, workingDirectory: String?) {
        let string = mutable.string as NSString
        let full = NSRange(location: 0, length: string.length)
        guard full.length > 0, full.length < 32_768 else { return }
        let base = workingDirectory.flatMap { $0.isEmpty ? nil : ($0 as NSString).expandingTildeInPath }
        normalizeExplicitLinks(in: mutable, full: full, base: base)
        guard let regex = pathRegex else { return }
        let matches = regex.matches(in: mutable.string, options: [], range: full)
        guard !matches.isEmpty else { return }
        // Walk backwards so earlier ranges stay valid as we add attributes.
        for match in matches.reversed() {
            var range = trimmed(match.range, in: string)
            guard range.length > 2 else { continue }
            var skipMatch = false
            let codeBlockKey = NSAttributedString.Key("com.caozc.corral.chatCodeBlock")
            mutable.enumerateAttributes(in: range, options: []) { attrs, _, stop in
                if attrs[.link] != nil || attrs[codeBlockKey] != nil {
                    skipMatch = true
                    stop.pointee = true
                }
            }
            if skipMatch { continue }
            range = extendOverSpaces(range, in: string, base: base)
            guard let url = target(for: string.substring(with: range), base: base) else { continue }
            mutable.addAttribute(.link, value: url, range: range)
            ChatMarkdown.applyLinkFont(to: mutable, in: range)
        }
    }

    enum LinkAction: Equatable {
        /// External URL with a non-file scheme (http, https, mailto, corral, ...):
        /// leave to the system handler.
        case external
        /// Existing local file: open with default app (or reveal in Finder for executables/bundles).
        case revealFile(URL)
        /// Existing local directory: open in Finder.
        case openDirectory(URL)
        /// Local or scheme-less link that does not exist on this Mac (or pure
        /// `#anchor`): swallow instead of letting AppKit pass it to
        /// `NSWorkspace.shared.open`, which fails with LaunchServices `-50`/`-43`.
        case unresolvableLocal
    }

    /// Classifies any `NSTextView` `.link` value into a safe local Finder action
    /// or `.external` for non-file URL schemes.
    static func classify(_ link: Any, workingDirectory: String? = nil) -> LinkAction {
        let base = workingDirectory.flatMap { $0.isEmpty ? nil : ($0 as NSString).expandingTildeInPath }
        if let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) {
            if url.isFileURL {
                guard let resolved = target(for: url.path, base: base) else {
                    return .unresolvableLocal
                }
                return resolved.hasDirectoryPath ? .openDirectory(resolved) : .revealFile(resolved)
            }
            if let barePath = bareFileLinePath(from: url) {
                guard let resolved = target(for: barePath, base: base) else {
                    return .unresolvableLocal
                }
                return resolved.hasDirectoryPath ? .openDirectory(resolved) : .revealFile(resolved)
            }
            if let scheme = url.scheme?.trimmingCharacters(in: .whitespacesAndNewlines), !scheme.isEmpty {
                return .external
            }
            let raw = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.hasPrefix("#"), !url.path.isEmpty else {
                return .unresolvableLocal
            }
            guard let resolved = target(for: url.path, base: base) else {
                return .unresolvableLocal
            }
            return resolved.hasDirectoryPath ? .openDirectory(resolved) : .revealFile(resolved)
        }
        if let rawString = link as? String {
            let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.contains("://") { return .external }
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return .unresolvableLocal }
            let path = stripFragment(from: trimmed)
            guard let resolved = target(for: path, base: base) else { return .unresolvableLocal }
            return resolved.hasDirectoryPath ? .openDirectory(resolved) : .revealFile(resolved)
        }
        return .external
    }

    /// Opens a local file with its default macOS application (falling back to
    /// its parent folder if no handler exists) or opens a directory in Finder;
    /// returns false for external URLs. Compiled out on iOS where paths belong
    /// to the dev machine.
    @discardableResult
    static func open(_ link: Any, workingDirectory: String? = nil) -> Bool {
        switch classify(link, workingDirectory: workingDirectory) {
        case .external:
            return false
        case .revealFile(let url):
            #if os(macOS)
            if isExecutableOrBundle(url) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else if !NSWorkspace.shared.open(url) {
                let parent = url.deletingLastPathComponent()
                if FileManager.default.fileExists(atPath: parent.path) {
                    NSWorkspace.shared.open(parent)
                }
            }
            #endif
            return true
        case .openDirectory(let url):
            #if os(macOS)
            NSWorkspace.shared.open(url)
            #endif
            return true
        case .unresolvableLocal:
            return true
        }
    }

    #if os(macOS)
    private static let executableExtensions: Set<String> = [
        "app", "command", "workflow", "action", "pkg", "mpkg",
        "scpt", "scptd", "tool", "terminal", "prefpane", "saver",
    ]

    /// Avoids launching executables or app bundles directly from chat output.
    private static func isExecutableOrBundle(_ url: URL) -> Bool {
        if executableExtensions.contains(url.pathExtension.lowercased()) {
            return true
        }
        guard let values = try? url.resourceValues(forKeys: [.contentTypeKey, .isApplicationKey]) else {
            return false
        }
        if values.isApplication == true {
            return true
        }
        if let type = values.contentType {
            return type.conforms(to: .applicationBundle) || type.conforms(to: .unixExecutable)
        }
        return false
    }
    #endif

    /// Rewrites explicit Markdown file links (`file://` or scheme-less local
    /// paths, with optional `:line` or `#fragment`) to clean local `file://`
    /// URLs while leaving external links (`http`, `https`, `mailto`, ...) intact.
    private static func normalizeExplicitLinks(
        in mutable: NSMutableAttributedString,
        full: NSRange,
        base: String?
    ) {
        var replacements: [(NSRange, URL)] = []
        mutable.enumerateAttribute(.link, in: full, options: []) { value, range, _ in
            guard let value else { return }
            switch classify(value, workingDirectory: base) {
            case .revealFile(let url), .openDirectory(let url):
                replacements.append((range, url))
            case .external, .unresolvableLocal:
                break
            }
        }
        for (range, url) in replacements {
            mutable.addAttribute(.link, value: url, range: range)
        }
    }

    private static func stripFragment(from raw: String) -> String {
        guard let hash = raw.firstIndex(of: "#") else { return raw }
        return String(raw[..<hash])
    }

    /// Foundation's `URL(string: "AGENTS.md:10")` parses `AGENTS.md` as an RFC 3986
    /// scheme when there is no leading slash; recognize bare `file.ext:line[:col]`
    /// so it resolves as a project-relative path instead of failing in LaunchServices.
    private static func bareFileLinePath(from url: URL) -> String? {
        let raw = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.contains("://"),
              let scheme = url.scheme, scheme.contains("."),
              locationSuffix?.firstMatch(in: raw, range: NSRange(location: 0, length: (raw as NSString).length)) != nil else {
            return nil
        }
        return raw.removingPercentEncoding ?? raw
    }

    /// The file URL a mention points to: the path itself when it exists,
    /// otherwise its existing parent folder.
    static func target(for raw: String, base: String?) -> URL? {
        var path = raw
        if let suffix = locationSuffix?.firstMatch(in: path, range: NSRange(location: 0, length: (path as NSString).length)) {
            path = (path as NSString).substring(to: suffix.range.location)
        }
        guard let resolved = resolve(path, base: base) else { return nil }
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: resolved, isDirectory: &isDirectory) {
            return URL(fileURLWithPath: resolved, isDirectory: isDirectory.boolValue)
        }
        // Only an explicit path (with a folder part) falls back to its folder.
        guard path.contains("/") else { return nil }
        let parent = (resolved as NSString).deletingLastPathComponent
        guard !parent.isEmpty, parent != "/", fm.fileExists(atPath: parent, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return URL(fileURLWithPath: parent, isDirectory: true)
    }

    private static func resolve(_ path: String, base: String?) -> String? {
        if path.hasPrefix("~") { return (path as NSString).expandingTildeInPath }
        if path.hasPrefix("/") { return path }
        guard let base else { return nil }
        return ((base as NSString).appendingPathComponent(path) as NSString).standardizingPath
    }

    /// Drop sentence punctuation the chat text leaves after a path.
    private static func trimmed(_ range: NSRange, in string: NSString) -> NSRange {
        var range = range
        while range.length > 1 {
            let last = string.character(at: NSMaxRange(range) - 1)
            guard let scalar = UnicodeScalar(last), ".,;!?)]}'\"".unicodeScalars.contains(scalar) else { break }
            range.length -= 1
        }
        return range
    }

    /// Paths with spaces ("My Documents"): the regex stops at the first space,
    /// so extend over ` + token` while the extended path exists on disk.
    private static func extendOverSpaces(_ range: NSRange, in string: NSString, base: String?) -> NSRange {
        var range = range
        let total = string.length
        while NSMaxRange(range) < total {
            let cursor = NSMaxRange(range)
            guard string.character(at: cursor) == 32 /* space */ else { break }
            var next = cursor + 1
            while next < total && string.character(at: next) == 32 { next += 1 }
            var end = next
            while end < total, let scalar = UnicodeScalar(string.character(at: end)),
                  spaceTokenCharacters.contains(scalar) { end += 1 }
            guard end > next else { break }
            let candidate = string.substring(with: NSRange(location: range.location, length: end - range.location))
            guard let resolved = resolve(candidate, base: base),
                  FileManager.default.fileExists(atPath: resolved) else { break }
            range.length = end - range.location
        }
        return range
    }
}

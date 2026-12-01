import CryptoKit
import Foundation

/// Stateless unified Corral session ID (`<runtime>:<8-char Crockford Base32>`).
/// Matches `cli/src/corral/corral_id.py` byte-for-byte so clients work identically offline.
nonisolated enum CorralID {
    static let alphabet: [Character] = Array("0123456789abcdefghjkmnpqrstvwxyz")
    static let suffixLength = 8

    static func derive(runtime runtimeID: String?, sessionID: String?) -> String {
        let rt = (runtimeID ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let sid = (sessionID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rt.isEmpty, !sid.isEmpty, rt != "shell" else { return "" }

        let digest = SHA256.hash(data: Data("\(rt):\(sid)".utf8))
        var bytes = digest.makeIterator()
        guard let b0 = bytes.next(),
              let b1 = bytes.next(),
              let b2 = bytes.next(),
              let b3 = bytes.next(),
              let b4 = bytes.next() else {
            return ""
        }
        let value = (UInt64(b0) << 32)
            | (UInt64(b1) << 24)
            | (UInt64(b2) << 16)
            | (UInt64(b3) << 8)
            | UInt64(b4)

        var suffix = ""
        suffix.reserveCapacity(suffixLength)
        for shift in stride(from: 35, through: 0, by: -5) {
            let idx = Int((value >> UInt64(shift)) & 0x1F)
            suffix.append(alphabet[idx])
        }
        return "\(rt):\(suffix)"
    }

    static func forSession(_ session: SessionSummary) -> String {
        if let explicit = session.corralID {
            let trimmed = explicit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmed.isEmpty {
                return ""
            }
            if trimmed.contains(":") {
                return trimmed
            }
            let derived = derive(runtime: session.runtime, sessionID: session.sessionID)
            return derived.isEmpty ? trimmed : derived
        }
        return derive(runtime: session.runtime, sessionID: session.sessionID)
    }

    private static func normalizeSuffix(_ raw: String) -> String {
        let cleaned = raw.replacingOccurrences(of: "-", with: "")
        guard cleaned.count == suffixLength else { return cleaned }
        return String(cleaned.map { ch -> Character in
            switch ch {
            case "i", "l": return "1"
            case "o": return "0"
            default: return ch
            }
        })
    }

    static func normalize(_ raw: String?) -> String {
        let text = (raw ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !text.isEmpty else { return "" }
        if let colon = text.firstIndex(of: ":") {
            let rt = text[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
            let suffix = normalizeSuffix(
                text[text.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            )
            return !rt.isEmpty && !suffix.isEmpty ? "\(rt):\(suffix)" : ""
        }
        return normalizeSuffix(text)
    }

    static func matches(_ session: SessionSummary, query: String) -> Bool {
        let cid = forSession(session)
        guard !cid.isEmpty else { return false }
        let norm = normalize(query)
        guard !norm.isEmpty else { return false }
        if norm.contains(":") {
            return cid == norm
        }
        if norm.count == suffixLength, let colon = cid.firstIndex(of: ":") {
            return String(cid[cid.index(after: colon)...]) == norm
        }
        return false
    }
}

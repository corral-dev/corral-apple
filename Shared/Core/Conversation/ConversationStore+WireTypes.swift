import Foundation
import Observation

nonisolated struct WireStreamEvent: Decodable, Sendable {
    let streamID: String?
    let op: String
    let rev: Int
    let firstRev: Int?
    let text: String?
    let delta: String?
    let afterSeq: Int?
    let complete: Bool
    let timestamp: Double?

    enum CodingKeys: String, CodingKey {
        case streamID = "stream_id"
        case op, rev, text, delta, complete, timestamp
        case firstRev = "first_rev"
        case afterSeq = "after_seq"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        streamID = container.decodeFlexibleOptionalString(forKey: .streamID)
        op = container.decodeFlexibleString(forKey: .op, default: "")
        rev = container.decodeFlexibleInt(forKey: .rev, default: 0)
        firstRev = container.contains(.firstRev) ? container.decodeFlexibleInt(forKey: .firstRev) : nil
        text = container.decodeFlexibleOptionalString(forKey: .text)
        delta = container.decodeFlexibleOptionalString(forKey: .delta)
        afterSeq = container.contains(.afterSeq) ? container.decodeFlexibleInt(forKey: .afterSeq) : nil
        complete = container.decodeFlexibleBool(forKey: .complete)
        timestamp = container.contains(.timestamp) ? container.decodeFlexibleDouble(forKey: .timestamp) : nil
    }

    init?(from dict: [String: Any]) {
        guard let op = dict["op"] as? String, !op.isEmpty else { return nil }
        self.op = op
        self.streamID = dict["stream_id"] as? String
        if let rev = dict["rev"] as? Int {
            self.rev = rev
        } else if let rev = dict["rev"] as? Double {
            self.rev = Int(rev)
        } else {
            self.rev = 0
        }
        self.firstRev = dict["first_rev"] as? Int
        self.text = dict["text"] as? String
        self.delta = dict["delta"] as? String
        if let after = dict["after_seq"] as? Int {
            self.afterSeq = after
        } else if let after = dict["after_seq"] as? Double {
            self.afterSeq = Int(after)
        } else {
            self.afterSeq = nil
        }
        self.complete = (dict["complete"] as? Bool) ?? false
        self.timestamp = dict["timestamp"] as? Double
    }
}

nonisolated enum DecodedConversationWireEvent: Sendable {
    case resync
    case ignored
    case historyReset(SessionMessagesResponse)
    case metadata(SessionSummary, UInt64?)
    case model(model: String?, reasoningLevel: String?, catalog: SessionModelsResponse?)
    case stream(WireStreamEvent)
    case messages([RichMessage], fromSeq: Int?, live: Bool?, attention: AttentionKind?, marker: String?)
    case fallback
}

nonisolated struct ConversationEventPayload: Decodable, Sendable {
    let resync: Bool
    let session: String?
    let kind: String?
    let live: Bool?
    let attention: AttentionKind?
    let marker: String?
    let summary: SessionSummary?
    let revision: UInt64?
    let fromSeq: Int?
    let message: RichMessage?
    let messages: [RichMessage]
    let streamID: String?
    let op: String?
    let rev: Int?
    let firstRev: Int?
    let text: String?
    let delta: String?
    let afterSeq: Int?
    let complete: Bool
    let timestamp: Double?
    let model: String?
    let reasoningLevel: String?
    let modelCatalog: SessionModelsResponse?

    enum CodingKeys: String, CodingKey {
        case resync, session, kind, live, attention, marker, summary, revision, epoch
        case fromSeq = "from_seq"
        case message, messages
        case streamID = "stream_id"
        case op, rev, text, delta, complete, timestamp
        case firstRev = "first_rev"
        case afterSeq = "after_seq"
        case model
        case reasoningLevel = "reasoning_level"
        case modelCatalog = "model_catalog"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        resync = container.decodeFlexibleBool(forKey: .resync)
        session = container.decodeFlexibleOptionalString(forKey: .session)
        kind = container.decodeFlexibleOptionalString(forKey: .kind)
        live = container.contains(.live) ? container.decodeFlexibleBool(forKey: .live) : nil
        attention = container.decodeFlexibleOptionalString(forKey: .attention)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .flatMap(AttentionKind.init(rawValue:))
        marker = container.contains(.marker) ? container.decodeFlexibleString(forKey: .marker) : nil
        summary = try? container.decodeIfPresent(SessionSummary.self, forKey: .summary)
        if container.contains(.revision) {
            revision = UInt64(max(0, container.decodeFlexibleDouble(forKey: .revision)))
        } else if container.contains(.epoch) {
            revision = UInt64(max(0, container.decodeFlexibleDouble(forKey: .epoch)))
        } else {
            revision = nil
        }
        fromSeq = container.contains(.fromSeq) ? container.decodeFlexibleInt(forKey: .fromSeq) : nil
        message = try? container.decodeIfPresent(RichMessage.self, forKey: .message)
        if let wrapped = try? container.decodeIfPresent([FailableDecodable<RichMessage>].self, forKey: .messages) {
            messages = wrapped.compactMap(\.value).filter { $0.seq > 0 }
        } else {
            messages = []
        }
        streamID = container.decodeFlexibleOptionalString(forKey: .streamID)
        op = container.decodeFlexibleOptionalString(forKey: .op)
        rev = container.contains(.rev) ? container.decodeFlexibleInt(forKey: .rev) : nil
        firstRev = container.contains(.firstRev) ? container.decodeFlexibleInt(forKey: .firstRev) : nil
        text = container.decodeFlexibleOptionalString(forKey: .text)
        delta = container.decodeFlexibleOptionalString(forKey: .delta)
        afterSeq = container.contains(.afterSeq) ? container.decodeFlexibleInt(forKey: .afterSeq) : nil
        complete = container.decodeFlexibleBool(forKey: .complete)
        timestamp = container.contains(.timestamp) ? container.decodeFlexibleDouble(forKey: .timestamp) : nil
        model = container.decodeFlexibleOptionalString(forKey: .model)
        reasoningLevel = container.decodeFlexibleOptionalString(forKey: .reasoningLevel)
        modelCatalog = try? container.decodeIfPresent(SessionModelsResponse.self, forKey: .modelCatalog)
    }

    var streamEvent: WireStreamEvent? {
        guard let op, !op.isEmpty else { return nil }
        return WireStreamEvent(from: [
            "op": op,
            "stream_id": streamID as Any,
            "rev": rev ?? 0,
            "first_rev": firstRev as Any,
            "text": text as Any,
            "delta": delta as Any,
            "after_seq": afterSeq as Any,
            "complete": complete,
            "timestamp": timestamp as Any,
        ].compactMapValues { value in
            if case Optional<Any>.none = value { return nil }
            return value
        })
    }
}

extension ConversationStore {
    @concurrent
    static func decodeWireEvent(from rawEnvelope: Data, expectedSession: String) async -> DecodedConversationWireEvent {
        guard let payload = try? RemoteJSONDecoder.decodeEnvelopeData(ConversationEventPayload.self, from: rawEnvelope) else {
            return .fallback
        }
        if payload.resync { return .resync }
        if let eventSession = payload.session, eventSession != expectedSession { return .ignored }
        let kind = payload.kind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch kind {
        case "attention", "echo", "command", "command_status", "receipt":
            return .fallback
        case "stream":
            if let stream = payload.streamEvent {
                return .stream(stream)
            }
            return .ignored
        case "history_reset":
            if let snapshot = try? RemoteJSONDecoder.decodeEnvelopeData(SessionMessagesResponse.self, from: rawEnvelope) {
                return .historyReset(snapshot)
            }
            return .ignored
        case "metadata":
            if let summary = payload.summary {
                return .metadata(summary, payload.revision)
            }
            return .ignored
        case "model":
            return .model(
                model: payload.model,
                reasoningLevel: payload.reasoningLevel,
                catalog: payload.modelCatalog
            )
        default:
            if let single = payload.message, single.seq > 0 {
                return .messages(
                    [single],
                    fromSeq: payload.fromSeq,
                    live: payload.live,
                    attention: payload.attention,
                    marker: payload.marker
                )
            }
            if !payload.messages.isEmpty {
                return .messages(
                    payload.messages,
                    fromSeq: payload.fromSeq,
                    live: payload.live,
                    attention: payload.attention,
                    marker: payload.marker
                )
            }
            return .ignored
        }
    }
}

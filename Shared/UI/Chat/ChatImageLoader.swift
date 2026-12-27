import CryptoKit
import Foundation
import ImageIO
import Network
import Observation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// System network path facts for choosing preview quality (Low Data Mode, cellular).
@MainActor
@Observable
final class ChatNetworkConditions {
    static let shared = ChatNetworkConditions()

    private(set) var isConstrained = false
    private(set) var isExpensive = false
    /// Exponentially weighted bytes/second of recent image transfers.
    private(set) var recentThroughput: Double?

    private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let constrained = path.isConstrained
            let expensive = path.isExpensive
            Task { @MainActor in
                self?.isConstrained = constrained
                self?.isExpensive = expensive
            }
        }
        monitor.start(queue: DispatchQueue(label: "corral.chat-images.path"))
    }

    func record(bytes: Int, seconds: TimeInterval) {
        // Tiny payloads are dominated by round-trip latency, not bandwidth.
        guard bytes >= 24_000, seconds > 0.01 else { return }
        let sample = Double(bytes) / seconds
        recentThroughput = recentThroughput.map { $0 * 0.6 + sample * 0.4 } ?? sample
    }
}

/// Loads host-made previews of message images with memory + disk caching.
/// One loader per open conversation; the host only resolves references the
/// message actually contains.
@MainActor
@Observable
final class ChatImageLoader {
    enum Outcome: Sendable {
        case image(PlatformImage)
        /// The host has no such file / message: hide bare mentions silently.
        case missing
        /// Transport or encode failure: worth a retry later.
        case failed

        var isMissing: Bool {
            if case .missing = self { return true }
            return false
        }
    }

    struct ImageFetchPayload: Sendable {
        let data: Data
        let mime: String
        let hostFlaggedAnimated: Bool
    }

    /// Injectable image fetch closure; production uses `RemoteClient.call("media.image")`,
    /// while real-path regression harnesses inject deterministic transport responses without
    /// stubbing `ChatImageLoader` or bypassing `renderedCache`.
    typealias ImageDataFetcher = @MainActor (Int, String, ChatImageTier) async throws -> ImageFetchPayload

    let diagrams: ChatDiagramStore
    @ObservationIgnored private var hostID: String
    private let sessionKey: String
    private weak var client: RemoteClient?
    @ObservationIgnored private let fetcher: ImageDataFetcher?
    @ObservationIgnored private var stateMachine: ChatImageStateMachine
    @ObservationIgnored private var retryTasks: [ChatImageRefKey: Task<Void, Never>] = [:]
    @ObservationIgnored private var trackedInlineSeqs: Set<Int> = []
    @ObservationIgnored private var boundMediaAvailable = false
    @ObservationIgnored private var boundConnectionGeneration = 0
    /// Bumped whenever the bound client connects or reconnects so rows and
    /// image tiles retry fetches that ran before the transport was ready.
    private(set) var clientGeneration = 0
    /// One app-wide bitmap cache. A loader per conversation used to own its own
    /// 48 MiB cost limit, so retained panes plus the open chat multiplied the
    /// real budget far past 48 MiB. Cache keys already carry host, session and
    /// tier, so sharing preserves per-conversation isolation. NSCache limits
    /// remain advisory; `purgeMemory()` releases everything under pressure.
    @MainActor private static let memory: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        cache.countLimit = 96
        return cache
    }()
    /// Raw encoded bytes for animated images (GIF/APNG/WebP) kept separate from
    /// static frame-0 bitmaps so animated tiles, inline attachments, and lightboxes
    /// play without re-reading disk on every SwiftUI pass.
    @MainActor private static let animatedMemory: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = 32 * 1024 * 1024
        cache.countLimit = 24
        return cache
    }()
    @ObservationIgnored private var inFlight: [String: Task<Outcome, Never>] = [:]
    @ObservationIgnored private var inFlightRaw: [String: Task<Data?, Never>] = [:]
    @ObservationIgnored private var missing: Set<String> = []
    /// Keys confirmed absent from the on-disk cache so synchronous cache probes
    /// during rendering never repeat `open()`/`read()` syscalls on MainActor.
    @ObservationIgnored private var diskMisses: Set<String> = []
    /// Message sequences where at least one prose `.mention` image actually
    /// resolved to a bitmap (memory, disk, or host), upgrading that row out of
    /// pure-AppKit text mode into the image-tile bubble.
    @ObservationIgnored private var resolvedMentionSeqs: Set<Int> = []
    /// Bumped when an inline image arrives or definitively fails, so the
    /// bubble can replace its placeholder or drop the attachment.
    private(set) var revision = 0
    /// Bumped only when a prose `.mention` image resolves to a real image.
    private(set) var mentionRevision = 0
    private struct RenderedCacheKey: Hashable {
        let seq: Int
        let dark: Bool
        let available: Bool
        let diagramsRevision: Int
        let text: String
    }
    @ObservationIgnored private var renderedCache: [RenderedCacheKey: AttributedString] = [:]
    @ObservationIgnored private var renderedCacheRevision = -1
    /// Quick Look target opened from an inline image attachment (macOS).
    var previewURL: URL?
    /// Supplies ordered conversation messages so gallery navigation traverses all conversation images.
    @ObservationIgnored var visibleMessagesProvider: (() -> [RichMessage])?
    #if os(iOS)
    /// Floating gesture viewer target opened from an inline or mention image attachment (iOS/iPadOS).
    var floatingPreview: FloatingImagePreviewItem?
    #else
    /// In-pane lightbox gallery target opened from an inline or tile image attachment (macOS).
    var macLightbox: MacImageLightboxItem?
    #endif
    @ObservationIgnored private var failedRefs: Set<String> = []
    #if DEBUG
    /// Inspection-only local bitmap for the production chat path; Release and
    /// ordinary conversations never set it.
    var localPreview: PlatformImage?

    /// Pre-populate cached previews in unit/layout tests for real URL refs without host IPC.
    func seedDebugPreview(_ image: PlatformImage, seq: Int, ref: String) {
        let cost = Self.cost(of: image)
        for tier in ChatImageTier.allCases {
            let key = cacheKey(seq: seq, ref: ref, tier: tier)
            diskMisses.remove(key)
            Self.memory.setObject(image, forKey: key as NSString, cost: cost)
        }
        resolvedMentionSeqs.insert(seq)
        mentionRevision &+= 1
        revision &+= 1
    }

    /// Pre-populate an animated GIF preview in unit/inspection harnesses without host IPC.
    func seedDebugAnimatedPreview(_ data: Data, seq: Int, ref: String) {
        guard let image = Self.decode(data) else { return }
        let cost = Self.cost(of: image)
        let isAnimated = AnimatedImageData.isAnimated(data)
        for tier in ChatImageTier.allCases {
            let key = cacheKey(seq: seq, ref: ref, tier: tier)
            diskMisses.remove(key)
            Self.memory.setObject(image, forKey: key as NSString, cost: cost)
            if isAnimated {
                Self.animatedMemory.setObject(data as NSData, forKey: key as NSString, cost: data.count)
            }
            writeDisk(data, forKey: key)
        }
        resolvedMentionSeqs.insert(seq)
        mentionRevision &+= 1
        revision &+= 1
    }

    /// Seed a single tier on disk only (leaving memory cold) to exercise tier fallback tests.
    func seedDebugDiskOnlyPreview(_ data: Data, seq: Int, ref: String, tier: ChatImageTier) {
        let key = cacheKey(seq: seq, ref: ref, tier: tier)
        diskMisses.remove(key)
        Self.memory.removeObject(forKey: key as NSString)
        renderedCache.removeAll(keepingCapacity: true)
        writeDisk(data, forKey: key)
    }

    func removeDebugDiskPreview(seq: Int, ref: String, tier: ChatImageTier) {
        let key = cacheKey(seq: seq, ref: ref, tier: tier)
        diskMisses.remove(key)
        Self.memory.removeObject(forKey: key as NSString)
        renderedCache.removeAll(keepingCapacity: true)
        try? FileManager.default.removeItem(at: diskURL(key))
    }

    func seedDebugNegativeState(seq: Int, ref: String, tier: ChatImageTier) {
        missing.insert(cacheKey(seq: seq, ref: ref, tier: tier))
        failedRefs.insert("\(seq)|\(ref)")
        _ = stateMachine.recordFailure(
            ChatImageRefKey(seq: seq, ref: ref),
            isDefinitiveMissing: true,
            hasLowerTierCache: false
        )
    }

    func hasDebugNegativeState(seq: Int, ref: String, tier: ChatImageTier) -> Bool {
        missing.contains(cacheKey(seq: seq, ref: ref, tier: tier))
            || failedRefs.contains("\(seq)|\(ref)")
            || stateMachine.isDefinitiveMissing(ChatImageRefKey(seq: seq, ref: ref))
    }
    #endif

    init(
        client: RemoteClient?,
        hostID: String,
        sessionKey: String,
        fetcher: ImageDataFetcher? = nil,
        retryDelays: [TimeInterval] = ChatImageStateMachine.defaultRetryDelays
    ) {
        self.client = client
        self.fetcher = fetcher
        self.stateMachine = ChatImageStateMachine(retryDelays: retryDelays)
        self.boundMediaAvailable = fetcher != nil || client?.supportsMediaImage == true
        self.boundConnectionGeneration = client?.connectionGeneration ?? 0
        diagrams = ChatDiagramStore(hostID: hostID)
        self.hostID = hostID
        self.sessionKey = sessionKey
    }

    /// Rebind to the active host connection when a cold-launched pane connects
    /// or recovers from a reconnect (including in-place reconnects on the same
    /// `RemoteClient` instance). Clears prior negative caches on a new live
    /// client or handshake so previously unreachable images retry automatically.
    func bind(client nextClient: RemoteClient?, hostID nextHostID: String) {
        let oldClientID = client.map(ObjectIdentifier.init)
        let newClientID = nextClient.map(ObjectIdentifier.init)
        let clientChanged = oldClientID != newClientID
        let hostChanged = !nextHostID.isEmpty && nextHostID != hostID
        let nextAvailable = fetcher != nil || nextClient?.supportsMediaImage == true
        let nextGen = nextClient?.connectionGeneration ?? 0
        let availabilityGained = nextAvailable && !boundMediaAvailable
        let connectionChanged = nextAvailable && nextGen != boundConnectionGeneration
        guard clientChanged || hostChanged || availabilityGained || connectionChanged else {
            boundMediaAvailable = nextAvailable
            boundConnectionGeneration = nextGen
            return
        }
        if hostChanged {
            hostID = nextHostID
            diskMisses.removeAll()
        }
        client = nextClient
        boundMediaAvailable = nextAvailable
        boundConnectionGeneration = nextGen
        renderedCache.removeAll(keepingCapacity: true)
        if nextClient != nil || fetcher != nil {
            cancelAllRetryTasks()
            missing.removeAll()
            failedRefs.removeAll()
            stateMachine.resetAllNegativeState()
            clientGeneration &+= 1
            revision &+= 1
        }
    }

    /// Release decoded previews; disk copies stay for a cheap reload.
    static func purgeMemory() {
        memory.removeAllObjects()
        animatedMemory.removeAllObjects()
        ChatImageAttachment.purgeScaledCache()
    }

    var isAvailable: Bool { fetcher != nil || client?.supportsMediaImage == true }

    /// True when `inlineImages` emitted at least one inline attachment or placeholder
    /// for `seq`, ensuring `ChatView.mediaRevision` always observes `revision` even if
    /// regex and Foundation Markdown parsing diverge.
    func hasTrackedInlineImages(seq: Int) -> Bool {
        trackedInlineSeqs.contains(seq)
    }

    /// Retries any refs stuck in transient failure (e.g. after returning to a pane or
    /// foregrounding the app) without waiting for a full transport reconnect.
    func retryTransientFailuresIfNeeded() {
        guard isAvailable else { return }
        let keys = stateMachine.resetTransientFailures()
        guard !keys.isEmpty else { return }
        let tier = inlineTier()
        for refKey in keys {
            retryTasks.removeValue(forKey: refKey)?.cancel()
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.load(seq: refKey.seq, ref: refKey.ref, tier: tier)
            }
        }
    }

    private func cancelAllRetryTasks() {
        for task in retryTasks.values { task.cancel() }
        retryTasks.removeAll()
    }

    /// Inline tier from the live route and path; never upgrades a user's full view.
    func inlineTier() -> ChatImageTier {
        let conditions = ChatNetworkConditions.shared
        return ChatImageTier.inline(
            isLocalRoute: client?.activeTransport == .local,
            isConstrained: conditions.isConstrained,
            isExpensive: conditions.isExpensive,
            recentThroughput: conditions.recentThroughput
        )
    }

    /// Best cached image at or above `tier`, without touching the network.
    func cachedImage(seq: Int, ref: String, tier: ChatImageTier) -> PlatformImage? {
        for candidate in ChatImageTier.allCases.reversed() where candidate >= tier {
            if let hit = cachedImageExactTier(seq: seq, ref: ref, tier: candidate) {
                return hit
            }
        }
        return nil
    }

    /// Best cached image preferring `>= preferredTier`, falling back to any valid
    /// lower-tier copy on memory or disk (for offline views, LAN tier upgrades,
    /// or host files that vanished after a cellular preview was cached).
    func bestCachedImage(seq: Int, ref: String, preferredTier: ChatImageTier) -> PlatformImage? {
        if let hit = cachedImage(seq: seq, ref: ref, tier: preferredTier) {
            return hit
        }
        for candidate in ChatImageTier.allCases.reversed() where candidate < preferredTier {
            if let hit = cachedImageExactTier(seq: seq, ref: ref, tier: candidate) {
                return hit
            }
        }
        return nil
    }

    private func cachedImageExactTier(seq: Int, ref: String, tier: ChatImageTier) -> PlatformImage? {
        let key = cacheKey(seq: seq, ref: ref, tier: tier)
        if let hit = Self.memory.object(forKey: key as NSString) { return hit }
        guard !diskMisses.contains(key) else { return nil }
        if let data = try? Data(contentsOf: diskURL(key)), let image = Self.decode(data) {
            Self.memory.setObject(image, forKey: key as NSString, cost: Self.cost(of: image))
            if AnimatedImageData.isAnimated(data) {
                Self.animatedMemory.setObject(data as NSData, forKey: key as NSString, cost: data.count)
            }
            return image
        }
        diskMisses.insert(key)
        return nil
    }

    /// Best cached raw bytes for an animated image at or above `tier`, without touching the network.
    func cachedAnimatedData(seq: Int, ref: String, tier: ChatImageTier) -> Data? {
        for candidate in ChatImageTier.allCases.reversed() where candidate >= tier {
            if let hit = cachedAnimatedDataExactTier(seq: seq, ref: ref, tier: candidate) {
                return hit
            }
        }
        return nil
    }

    /// Best cached animated image bytes preferring `>= preferredTier`, falling back
    /// to lower tiers when higher tiers are absent.
    func bestCachedAnimatedData(seq: Int, ref: String, preferredTier: ChatImageTier) -> Data? {
        if let hit = cachedAnimatedData(seq: seq, ref: ref, tier: preferredTier) {
            return hit
        }
        for candidate in ChatImageTier.allCases.reversed() where candidate < preferredTier {
            if let hit = cachedAnimatedDataExactTier(seq: seq, ref: ref, tier: candidate) {
                return hit
            }
        }
        return nil
    }

    private func cachedAnimatedDataExactTier(seq: Int, ref: String, tier: ChatImageTier) -> Data? {
        let key = cacheKey(seq: seq, ref: ref, tier: tier)
        if let hit = Self.animatedMemory.object(forKey: key as NSString) {
            return hit as Data
        }
        guard !diskMisses.contains(key) else { return nil }
        if let data = try? Data(contentsOf: diskURL(key)) {
            if AnimatedImageData.isAnimated(data) {
                Self.animatedMemory.setObject(data as NSData, forKey: key as NSString, cost: data.count)
                return data
            }
        } else {
            diskMisses.insert(key)
        }
        return nil
    }

    /// Memory-only check plus already-confirmed mention resolutions, used by
    /// the Mac pure-AppKit row fast path to avoid main-thread disk I/O and
    /// placeholder churn on non-existent prose path mentions.
    func hasResolvedMentionImage(seq: Int, references: [ChatImageReference]) -> Bool {
        guard isAvailable else { return false }
        if resolvedMentionSeqs.contains(seq) { return true }
        let tier = inlineTier()
        for reference in references where reference.kind == .mention {
            for candidate in ChatImageTier.allCases.reversed() where candidate >= tier {
                let key = cacheKey(seq: seq, ref: reference.ref, tier: candidate)
                if Self.memory.object(forKey: key as NSString) != nil {
                    resolvedMentionSeqs.insert(seq)
                    return true
                }
            }
        }
        return false
    }

    /// Asynchronously probe prose `.mention` image references for a pure-AppKit
    /// message row. Only if at least one mention resolves to an actual image
    /// does the row upgrade to the SwiftUI image-tile bubble.
    func prepareMentionImages(in text: String, seq: Int) async {
        guard isAvailable, seq > 0, ChatImageReference.mightContainImage(text) else { return }
        let mentions = ChatImageReferenceCache.references(in: text).filter { $0.kind == .mention }
        guard !mentions.isEmpty else { return }
        let tier = inlineTier()
        var foundImage = false
        for reference in mentions {
            if case .image = await load(seq: seq, ref: reference.ref, tier: tier) {
                foundImage = true
            }
        }
        if foundImage, resolvedMentionSeqs.insert(seq).inserted {
            mentionRevision &+= 1
        }
    }

    func load(seq: Int, ref: String, tier: ChatImageTier) async -> Outcome {
        let refKey = ChatImageRefKey(seq: seq, ref: ref)
        if let image = cachedImage(seq: seq, ref: ref, tier: tier) {
            failedRefs.remove("\(seq)|\(ref)")
            retryTasks.removeValue(forKey: refKey)?.cancel()
            if stateMachine.recordSuccess(refKey, tier: tier) {
                renderedCache.removeAll(keepingCapacity: true)
                revision &+= 1
            }
            return .image(image)
        }
        let key = cacheKey(seq: seq, ref: ref, tier: tier)
        if missing.contains(key) {
            if let fallback = bestCachedImage(seq: seq, ref: ref, preferredTier: tier) {
                failedRefs.remove("\(seq)|\(ref)")
                _ = stateMachine.recordSuccess(refKey, tier: .low)
                return .image(fallback)
            }
            return .missing
        }
        if let running = inFlight[key] {
            let runningOutcome = await running.value
            if case .image = runningOutcome { return runningOutcome }
            if let fallback = bestCachedImage(seq: seq, ref: ref, preferredTier: tier) {
                failedRefs.remove("\(seq)|\(ref)")
                return .image(fallback)
            }
            return runningOutcome
        }
        stateMachine.markLoading(refKey)
        retryTasks.removeValue(forKey: refKey)?.cancel()
        let task = Task { await self.fetch(seq: seq, ref: ref, tier: tier, key: key) }
        inFlight[key] = task
        let outcome = await task.value
        inFlight[key] = nil
        if case .missing = outcome { missing.insert(key) }
        if case .image = outcome { return outcome }
        // Never downgrade a valid lower-tier cached image to missing/failed.
        if let fallback = bestCachedImage(seq: seq, ref: ref, preferredTier: tier) {
            failedRefs.remove("\(seq)|\(ref)")
            _ = stateMachine.recordFailure(
                refKey,
                isDefinitiveMissing: outcome.isMissing,
                hasLowerTierCache: true
            )
            return .image(fallback)
        }
        let isDefinitiveMissing = outcome.isMissing || failedRefs.contains("\(seq)|\(ref)")
        let retryDelay = stateMachine.recordFailure(
            refKey,
            isDefinitiveMissing: isDefinitiveMissing,
            hasLowerTierCache: false
        )
        if !isDefinitiveMissing {
            if let retryDelay, isAvailable {
                scheduleRetry(for: refKey, tier: tier, after: retryDelay)
            } else if stateMachine.isTransientRetryExhausted(refKey) {
                client?.diagnose(.mediaRetryExhausted, method: WireProtocol.mMediaImage)
            }
        }
        return outcome
    }

    private func scheduleRetry(for refKey: ChatImageRefKey, tier: ChatImageTier, after delay: TimeInterval) {
        retryTasks[refKey]?.cancel()
        retryTasks[refKey] = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard !Task.isCancelled, let self else { return }
            self.retryTasks[refKey] = nil
            guard self.isAvailable else { return }
            _ = await self.load(seq: refKey.seq, ref: refKey.ref, tier: tier)
        }
    }

    /// Ensures any rendered inline placeholder self-drives its fetch even if the
    /// outer view layer missed a prepare hook or returned from a transient error.
    private func schedulePlaceholderLoadIfNeeded(seq: Int, ref: String, tier: ChatImageTier) {
        let refKey = ChatImageRefKey(seq: seq, ref: ref)
        guard isAvailable, retryTasks[refKey] == nil else { return }
        let decision = stateMachine.scheduleDecision(for: refKey, hasCachedImage: false)
        switch decision {
        case .loadNow:
            retryTasks[refKey] = Task { @MainActor [weak self] in
                guard !Task.isCancelled, let self else { return }
                self.retryTasks[refKey] = nil
                guard self.isAvailable else { return }
                _ = await self.load(seq: seq, ref: ref, tier: tier)
            }
        case let .retryAfter(delay):
            scheduleRetry(for: refKey, tier: tier, after: delay)
        case .skip:
            break
        }
    }

    /// Full-quality copy written to a temporary file for Quick Look without
    /// decoding a full-resolution bitmap into `Self.memory`.
    func fullImageFile(seq: Int, ref: String, name: String) async -> URL? {
        let key = cacheKey(seq: seq, ref: ref, tier: .full)
        let data: Data?
        #if DEBUG
        if ref.hasPrefix("corral-preview://") {
            guard case .image = await load(seq: seq, ref: ref, tier: .full) else { return nil }
            data = try? Data(contentsOf: diskURL(key))
        } else {
            data = await fetchRawBytes(seq: seq, ref: ref, tier: .full, key: key)
        }
        #else
        data = await fetchRawBytes(seq: seq, ref: ref, tier: .full, key: key)
        #endif
        guard let data else { return nil }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-quicklook", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = (name as NSString).deletingPathExtension
        let safe = base.isEmpty ? "image" : base.replacingOccurrences(of: "/", with: "_")
        let file = folder.appendingPathComponent(safe).appendingPathExtension(Self.fileExtension(of: data))
        do {
            try data.write(to: file, options: .atomic)
            return file
        } catch {
            return nil
        }
    }

    /// Bubble text with diagrams and inline images at their Markdown positions.
    /// Reading `revision` here registers Observation for image completion.
    func rendered(text: String, dark: Bool, seq: Int) -> AttributedString {
        let rev = revision
        let available = isAvailable
        let diagramsRev = diagrams.revision(text: text, dark: dark)
        if renderedCacheRevision != rev {
            renderedCache.removeAll(keepingCapacity: true)
            renderedCacheRevision = rev
        }
        let key = RenderedCacheKey(
            seq: seq, dark: dark, available: available, diagramsRevision: diagramsRev, text: text
        )
        if let hit = renderedCache[key] {
            return hit
        }
        let result = inlineImages(in: diagrams.attributed(text: text, dark: dark), source: text, seq: seq)
        if renderedCache.count >= 64 {
            renderedCache.removeAll(keepingCapacity: true)
        }
        renderedCache[key] = result
        return result
    }

    /// Start inline previews for every explicit Markdown image or image link in the message.
    func prepareImages(in text: String, seq: Int) async {
        guard text.contains("![") || ChatImageReference.mightContainImage(text) else { return }
        var requested = Set<String>()
        for candidate in inlineCandidates(in: ChatMarkdown.attributed(text), source: text) {
            guard requested.insert(candidate.ref).inserted else { continue }
            _ = await load(seq: seq, ref: candidate.ref, tier: inlineTier())
            if requested.count >= ChatImageReference.maxPerMessage { break }
        }
    }

    private struct InlineImageCandidate {
        enum SourceKind {
            case image
            case link
        }

        let ref: String
        let alt: String
        let insertionAt: Int
        let kind: SourceKind
    }

    /// Collect inline image declarations (`![alt](url)`) and non-code Markdown image
    /// links (`[label](image-url)`), resolving link insertion points to the end of the
    /// enclosing paragraph, heading, list item, or Markdown table so mid-sentence prose
    /// never splits across an attachment.
    private func inlineCandidates(in base: AttributedString, source: String) -> [InlineImageCandidate] {
        guard source.contains("![") || ChatImageReference.mightContainImage(source) else { return [] }
        var hasPotentialRun = false
        for run in base.runs {
            if run.imageURL != nil {
                hasPotentialRun = true
                break
            }
            if let url = run.link, ChatImageReference.isImageURL(url), !Self.isCodeRun(run) {
                hasPotentialRun = true
                break
            }
        }
        guard hasPotentialRun else { return [] }

        let runs = Array(base.runs)
        var cachedTableLayouts: [MarkdownTableProjection.Layout]?
        var candidates: [InlineImageCandidate] = []
        var seenAtRef = Set<String>()
        var embeddedImageKeys = Set<String>()

        // Pass 1: collect explicit `![alt](url)` image runs so redundant
        // `[filename](file:///same/path)` links right below them stay clickable
        // without duplicating a second full-size image attachment in the same bubble.
        for run in runs {
            guard let url = run.imageURL else { continue }
            let ref = resolveRef(url, in: source)
            embeddedImageKeys.insert(Self.canonicalImageIdentity(ref))
        }

        for (idx, run) in runs.enumerated() {
            if let url = run.imageURL {
                let nsRange = NSRange(run.range, in: base)
                let alt = String(base[run.range].characters)
                let ref = resolveRef(url, in: source)
                let at = NSMaxRange(nsRange)
                if seenAtRef.insert("\(at)|\(ref)").inserted {
                    candidates.append(InlineImageCandidate(ref: ref, alt: alt, insertionAt: at, kind: .image))
                }
                continue
            }
            guard let url = run.link, ChatImageReference.isImageURL(url) else { continue }
            guard !Self.isCodeRun(run) else { continue }
            let ref = resolveRef(url, in: source)
            if embeddedImageKeys.contains(Self.canonicalImageIdentity(ref)) {
                continue
            }
            let tableLayouts: [MarkdownTableProjection.Layout]
            if let existing = cachedTableLayouts {
                tableLayouts = existing
            } else {
                let computed = MarkdownTableProjection.layouts(in: base)
                cachedTableLayouts = computed
                tableLayouts = computed
            }
            let nsRange = NSRange(run.range, in: base)
            let at = Self.linkInsertionOffset(
                forRunAt: idx,
                nsRange: nsRange,
                in: base,
                runs: runs,
                tableLayouts: tableLayouts
            )
            guard seenAtRef.insert("\(at)|\(ref)").inserted else { continue }
            let alt = String(base[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
            candidates.append(InlineImageCandidate(ref: ref, alt: alt, insertionAt: at, kind: .link))
        }
        return Array(candidates.prefix(ChatImageReference.maxPerMessage))
    }

    private static func canonicalImageIdentity(_ ref: String) -> String {
        var normalized = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.lowercased().hasPrefix("file://") {
            if let url = URL(string: normalized), url.isFileURL {
                normalized = url.standardizedFileURL.path
            } else {
                normalized = String(normalized.dropFirst("file://".count))
            }
        }
        if let decoded = normalized.removingPercentEncoding {
            normalized = decoded
        }
        return normalized
    }

    private static func isCodeRun(_ run: AttributedString.Runs.Run) -> Bool {
        if run.inlinePresentationIntent?.contains(.code) == true { return true }
        return run.presentationIntent?.components.contains {
            if case .codeBlock = $0.kind { return true }
            return false
        } ?? false
    }

    private static func linkInsertionOffset(
        forRunAt index: Int,
        nsRange: NSRange,
        in base: AttributedString,
        runs: [AttributedString.Runs.Run],
        tableLayouts: [MarkdownTableProjection.Layout]
    ) -> Int {
        if let table = tableLayouts.first(where: { NSLocationInRange(nsRange.location, $0.range) }) {
            return NSMaxRange(table.range)
        }
        if let blockID = enclosingBlockIdentity(in: runs[index].presentationIntent) {
            var endUpper = runs[index].range.upperBound
            if index + 1 < runs.count {
                for nextRun in runs[(index + 1)...] {
                    guard nextRun.presentationIntent?.components.contains(where: { $0.identity == blockID }) == true else {
                        break
                    }
                    endUpper = nextRun.range.upperBound
                }
            }
            return NSMaxRange(NSRange(runs[index].range.lowerBound..<endUpper, in: base))
        }
        return NSMaxRange(nsRange)
    }

    private static func enclosingBlockIdentity(in intent: PresentationIntent?) -> Int? {
        guard let components = intent?.components else { return nil }
        for component in components {
            switch component.kind {
            case .paragraph, .header, .listItem:
                return component.identity
            default:
                continue
            }
        }
        return nil
    }

    /// Map a Foundation Markdown URL back to the exact verbatim substring expected by the host preview RPC.
    private func resolveRef(_ url: URL, in source: String) -> String {
        let raw = url.absoluteString
        if source.contains(raw) { return raw }
        let parsed = ChatImageReferenceCache.references(in: source)
        let standardized = url.standardized
        let decodedRaw = raw.removingPercentEncoding
        if let match = parsed.first(where: { item in
            if item.ref == raw { return true }
            if let decodedRaw, item.ref.removingPercentEncoding == decodedRaw { return true }
            if let itemURL = URL(string: item.ref), itemURL.standardized == standardized { return true }
            return item.ref == url.path
        }) {
            return match.ref
        }
        return raw
    }

    /// Replace each Markdown image run or inline image link with a block attachment
    /// in reading order, keeping surrounding paragraphs and tables intact.
    private func inlineImages(in base: AttributedString, source: String, seq: Int) -> AttributedString {
        let candidates = inlineCandidates(in: base, source: source)
        guard !candidates.isEmpty else { return base }
        if seq > 0 { trackedInlineSeqs.insert(seq) }
        let tier = inlineTier()
        let available = isAvailable

        var grouped: [Int: [ChatImageAttachment]] = [:]
        var insertionOffsets: [Int] = []
        for candidate in candidates {
            let refKey = ChatImageRefKey(seq: seq, ref: candidate.ref)
            let hit = bestCachedImage(seq: seq, ref: candidate.ref, preferredTier: tier)
            let animated = bestCachedAnimatedData(seq: seq, ref: candidate.ref, preferredTier: tier)
            if hit == nil, stateMachine.isDefinitiveMissing(refKey) || failedRefs.contains("\(seq)|\(candidate.ref)") {
                continue
            }
            if candidate.kind == .link, hit == nil, !available {
                continue
            }
            if hit == nil, seq > 0, available {
                schedulePlaceholderLoadIfNeeded(seq: seq, ref: candidate.ref, tier: tier)
            }
            let fallbackName = (candidate.ref as NSString).lastPathComponent
            let imageName = candidate.alt.isEmpty ? fallbackName : candidate.alt
            #if os(macOS)
            let attachment = ChatImageAttachment(
                ref: candidate.ref,
                alt: candidate.alt,
                image: hit,
                animatedData: animated,
                displayScale: Self.displayScale,
                open: { [weak self] in
                    self?.openFullImage(seq: seq, ref: candidate.ref, name: imageName, previewImage: hit)
                },
                contextMenu: { [weak self] in
                    guard let self else { return nil }
                    return MacChatImageActions.makeContextMenu(
                        title: imageName,
                        ref: candidate.ref,
                        image: hit,
                        rawData: animated,
                        onPreview: { [weak self] in
                            self?.openFullImage(seq: seq, ref: candidate.ref, name: imageName, previewImage: hit)
                        },
                        loadFileURL: { [weak self] in
                            await self?.fullImageFile(seq: seq, ref: candidate.ref, name: imageName)
                        }
                    )
                }
            )
            #else
            let attachment = ChatImageAttachment(
                ref: candidate.ref,
                alt: candidate.alt,
                image: hit,
                animatedData: animated,
                displayScale: Self.displayScale
            ) { [weak self] in
                self?.openFullImage(seq: seq, ref: candidate.ref, name: imageName, previewImage: hit)
            }
            #endif
            if grouped[candidate.insertionAt] == nil {
                insertionOffsets.append(candidate.insertionAt)
            }
            grouped[candidate.insertionAt, default: []].append(attachment)
        }
        guard !insertionOffsets.isEmpty else { return base }

        let output = NSMutableAttributedString(attributedString: NSAttributedString(base))
        let blockStyle = NSMutableParagraphStyle()
        blockStyle.firstLineHeadIndent = 0
        blockStyle.headIndent = 0
        blockStyle.paragraphSpacingBefore = 6
        blockStyle.paragraphSpacing = 6

        for at in insertionOffsets.sorted(by: >) {
            guard let attachments = grouped[at], !attachments.isEmpty else { continue }
            let insertion = NSMutableAttributedString()
            let string = output.string as NSString
            let safeAt = min(at, string.length)
            if safeAt > 0, string.substring(with: NSRange(location: safeAt - 1, length: 1)) != "\n" {
                insertion.append(NSAttributedString(string: "\n"))
            }
            for (offset, attachment) in attachments.enumerated() {
                if offset > 0 {
                    insertion.append(NSAttributedString(string: "\n"))
                }
                let item = NSMutableAttributedString(attachment: attachment)
                item.addAttribute(.paragraphStyle, value: blockStyle, range: NSRange(location: 0, length: item.length))
                #if os(macOS)
                item.addAttribute(.cursor, value: NSCursor.pointingHand, range: NSRange(location: 0, length: item.length))
                #endif
                insertion.append(item)
            }
            if safeAt < string.length, string.substring(with: NSRange(location: safeAt, length: 1)) != "\n" {
                insertion.append(NSAttributedString(string: "\n"))
            }
            output.insert(insertion, at: safeAt)
        }
        return AttributedString(output)
    }

    func openFullImage(seq: Int, ref: String, name: String, previewImage: PlatformImage? = nil) {
        #if os(iOS)
        let tier = inlineTier()
        let tappedInitial = previewImage ?? cachedImage(seq: seq, ref: ref, tier: tier)
        let (pages, initialIndex) = buildConversationGallery(
            tappedSeq: seq,
            tappedRef: ref,
            tappedName: name,
            tappedImage: tappedInitial,
            tier: tier
        )
        floatingPreview = FloatingImagePreviewItem(pages: pages, initialIndex: initialIndex)
        #else
        let tier = inlineTier()
        let tappedInitial = previewImage ?? cachedImage(seq: seq, ref: ref, tier: tier)
        let (pages, initialIndex) = buildMacLightboxGallery(
            tappedSeq: seq,
            tappedRef: ref,
            tappedName: name,
            tappedImage: tappedInitial,
            tier: tier
        )
        macLightbox = MacImageLightboxItem(pages: pages, initialIndex: initialIndex)
        #endif
    }

    #if os(iOS)
    private func buildConversationGallery(
        tappedSeq: Int,
        tappedRef: String,
        tappedName: String,
        tappedImage: PlatformImage?,
        tier: ChatImageTier
    ) -> (pages: [FloatingImagePage], initialIndex: Int) {
        let messages = visibleMessagesProvider?() ?? []
        var pages: [FloatingImagePage] = []
        var tappedIndex: Int?

        for message in messages where message.seq > 0 {
            guard let text = message.text, !text.isEmpty else { continue }
            let refs = ChatImageReferenceCache.references(in: text)
            for reference in refs {
                let isTapped = (message.seq == tappedSeq && reference.ref == tappedRef)
                if failedRefs.contains("\(message.seq)|\(reference.ref)") && !isTapped {
                    continue
                }
                let cached = cachedImage(seq: message.seq, ref: reference.ref, tier: tier)
                let cachedAnimated = cachedAnimatedData(seq: message.seq, ref: reference.ref, tier: tier)
                if reference.kind == .mention && cached == nil && !isTapped {
                    continue
                }
                if isTapped {
                    tappedIndex = pages.count
                }
                let pageSeq = message.seq
                let pageRef = reference.ref
                let pageName = isTapped && !tappedName.isEmpty ? tappedName : reference.displayName
                pages.append(FloatingImagePage(
                    key: "\(pageSeq)|\(pageRef)",
                    title: pageName,
                    initialImage: isTapped ? (tappedImage ?? cached) : cached,
                    animatedData: cachedAnimated
                ) { [weak self] in
                    await self?.fullImagePayload(seq: pageSeq, ref: pageRef, name: pageName)
                })
            }
        }

        if let tappedIndex {
            return (pages, tappedIndex)
        }

        let fallback = FloatingImagePage(
            key: "\(tappedSeq)|\(tappedRef)",
            title: tappedName,
            initialImage: tappedImage,
            animatedData: cachedAnimatedData(seq: tappedSeq, ref: tappedRef, tier: tier)
        ) { [weak self] in
            await self?.fullImagePayload(seq: tappedSeq, ref: tappedRef, name: tappedName)
        }
        return ([fallback], 0)
    }

    func fullImagePayload(seq: Int, ref: String, name: String) async -> FloatingImagePreviewItem.LoadedPayload? {
        guard let url = await fullImageFile(seq: seq, ref: ref, name: name) else { return nil }
        let (decoded, animatedData) = await Task.detached(priority: .userInitiated) { () -> (UIImage?, Data?) in
            let anim: Data? = if AnimatedImageData.isAnimated(at: url), let raw = try? Data(contentsOf: url) {
                raw
            } else {
                nil
            }
            return (FloatingImagePreviewItem.decodeImage(from: url), anim)
        }.value
        return FloatingImagePreviewItem.LoadedPayload(image: decoded, fileURL: url, animatedData: animatedData)
    }
    #else
    private func buildMacLightboxGallery(
        tappedSeq: Int,
        tappedRef: String,
        tappedName: String,
        tappedImage: PlatformImage?,
        tier: ChatImageTier
    ) -> (pages: [MacImageLightboxPage], initialIndex: Int) {
        let messages = visibleMessagesProvider?() ?? []
        var pages: [MacImageLightboxPage] = []
        var tappedIndex: Int?

        for message in messages where message.seq > 0 {
            guard let text = message.text, !text.isEmpty else { continue }
            let refs = ChatImageReferenceCache.references(in: text)
            for reference in refs {
                let isTapped = (message.seq == tappedSeq && reference.ref == tappedRef)
                if failedRefs.contains("\(message.seq)|\(reference.ref)") && !isTapped {
                    continue
                }
                let cached = cachedImage(seq: message.seq, ref: reference.ref, tier: tier)
                let cachedAnimated = cachedAnimatedData(seq: message.seq, ref: reference.ref, tier: tier)
                if reference.kind == .mention && cached == nil && !isTapped {
                    continue
                }
                if isTapped {
                    tappedIndex = pages.count
                }
                let pageSeq = message.seq
                let pageRef = reference.ref
                let pageName = isTapped && !tappedName.isEmpty ? tappedName : reference.displayName
                pages.append(MacImageLightboxPage(
                    key: "\(pageSeq)|\(pageRef)",
                    title: pageName,
                    ref: pageRef,
                    initialImage: isTapped ? (tappedImage ?? cached) : cached,
                    rawData: cachedAnimated,
                    loadFileURL: { [weak self] in
                        await self?.fullImageFile(seq: pageSeq, ref: pageRef, name: pageName)
                    }
                ))
            }
        }

        if let tappedIndex {
            return (pages, tappedIndex)
        }

        let fallbackTitle = tappedName.isEmpty ? (tappedRef as NSString).lastPathComponent : tappedName
        let fallback = MacImageLightboxPage(
            key: "\(tappedSeq)|\(tappedRef)",
            title: fallbackTitle,
            ref: tappedRef,
            initialImage: tappedImage,
            rawData: cachedAnimatedData(seq: tappedSeq, ref: tappedRef, tier: tier),
            loadFileURL: { [weak self] in
                await self?.fullImageFile(seq: tappedSeq, ref: tappedRef, name: fallbackTitle)
            }
        )
        return ([fallback], 0)
    }
    #endif

    private static var displayScale: CGFloat {
        #if canImport(UIKit)
        // The live scene's scale, not `UIScreen.main`: a folding iPhone or a
        // mirrored window may show this app on a different display.
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.traitCollection.displayScale ?? 3
        #else
        NSScreen.main?.backingScaleFactor ?? 2
        #endif
    }

    // MARK: - Private

    private enum RawOutcome {
        case data(Data, needsFullAnimatedFile: Bool)
        case missing
        case failed
    }

    /// Single commit entry shared by BOTH inline `fetch` and lightbox/raw `fetchRawBytes`.
    /// Updates memory + animated caches, writes disk, clears stale negative state, invalidates
    /// `renderedCache`, and bumps `revision` so placeholders immediately upgrade to real images.
    @discardableResult
    private func commitLoadedImageData(
        _ data: Data,
        seq: Int,
        ref: String,
        tier: ChatImageTier,
        key: String,
        syncDiskWrite: Bool
    ) async -> PlatformImage? {
        let payload = data
        let (cgImage, isAnimated) = await Task.detached(priority: .userInitiated) {
            (Self.decodeCGImage(payload), AnimatedImageData.isAnimated(payload))
        }.value
        guard let cgImage else {
            failedRefs.insert("\(seq)|\(ref)")
            _ = stateMachine.recordFailure(
                ChatImageRefKey(seq: seq, ref: ref),
                isDefinitiveMissing: true,
                hasLowerTierCache: bestCachedImage(seq: seq, ref: ref, preferredTier: tier) != nil
            )
            renderedCache.removeAll(keepingCapacity: true)
            revision &+= 1
            return nil
        }
        let image = Self.wrapDisplayImage(cgImage)
        Self.memory.setObject(image, forKey: key as NSString, cost: Self.cost(of: image))
        if isAnimated {
            Self.animatedMemory.setObject(data as NSData, forKey: key as NSString, cost: data.count)
        }
        let refKey = ChatImageRefKey(seq: seq, ref: ref)
        retryTasks.removeValue(forKey: refKey)?.cancel()
        failedRefs.remove("\(seq)|\(ref)")
        for lowerTier in ChatImageTier.allCases where lowerTier <= tier {
            missing.remove(cacheKey(seq: seq, ref: ref, tier: lowerTier))
        }
        _ = stateMachine.recordSuccess(refKey, tier: tier)
        if syncDiskWrite {
            writeDisk(data, forKey: key)
        } else {
            writeDiskAsync(data, forKey: key)
        }
        renderedCache.removeAll(keepingCapacity: true)
        revision &+= 1
        return image
    }

    private func fetch(seq: Int, ref: String, tier: ChatImageTier, key: String) async -> Outcome {
        #if DEBUG
        if ref.hasPrefix("corral-preview://"), let localPreview {
            Self.memory.setObject(localPreview, forKey: key as NSString, cost: Self.cost(of: localPreview))
            _ = stateMachine.recordSuccess(ChatImageRefKey(seq: seq, ref: ref), tier: tier)
            renderedCache.removeAll(keepingCapacity: true)
            revision &+= 1
            return .image(localPreview)
        }
        #endif
        switch await requestImageData(seq: seq, ref: ref, tier: tier) {
        case .missing:
            return .missing
        case .failed:
            return .failed
        case let .data(initialData, needsFullAnimatedFile):
            var data = initialData
            if needsFullAnimatedFile, tier >= .high,
               let fullAnimated = await fetchOriginalAnimatedViaMediaFile(seq: seq, ref: ref) {
                data = fullAnimated
            }
            guard let image = await commitLoadedImageData(
                data, seq: seq, ref: ref, tier: tier, key: key, syncDiskWrite: false
            ) else {
                return .failed
            }
            return .image(image)
        }
    }

    private func fetchRawBytes(seq: Int, ref: String, tier: ChatImageTier, key: String) async -> Data? {
        if let diskData = try? Data(contentsOf: diskURL(key)), Self.hasValidImageHeader(diskData) {
            if AnimatedImageData.isAnimated(diskData) {
                Self.animatedMemory.setObject(diskData as NSData, forKey: key as NSString, cost: diskData.count)
            }
            // If an earlier inline load had left a placeholder, promote the valid
            // full-tier disk copy into memory and bump `revision` immediately.
            let refKey = ChatImageRefKey(seq: seq, ref: ref)
            if Self.memory.object(forKey: key as NSString) == nil || stateMachine.phase(for: refKey) != .ready(highestTier: tier) {
                _ = await commitLoadedImageData(
                    diskData, seq: seq, ref: ref, tier: tier, key: key, syncDiskWrite: false
                )
            }
            return diskData
        }
        if missing.contains(key) { return nil }
        if let running = inFlightRaw[key] { return await running.value }
        let task = Task { () -> Data? in
            switch await self.requestImageData(seq: seq, ref: ref, tier: tier) {
            case .missing:
                self.missing.insert(key)
                return nil
            case .failed:
                return nil
            case let .data(initialData, needsFullAnimatedFile):
                var data = initialData
                if needsFullAnimatedFile,
                   let fullAnimated = await self.fetchOriginalAnimatedViaMediaFile(seq: seq, ref: ref) {
                    data = fullAnimated
                }
                guard Self.hasValidImageHeader(data) else {
                    self.failedRefs.insert("\(seq)|\(ref)")
                    self.renderedCache.removeAll(keepingCapacity: true)
                    self.revision &+= 1
                    return nil
                }
                _ = await self.commitLoadedImageData(
                    data, seq: seq, ref: ref, tier: tier, key: key, syncDiskWrite: true
                )
                return data
            }
        }
        inFlightRaw[key] = task
        let data = await task.value
        inFlightRaw[key] = nil
        return data
    }

    /// Chunked `media.file` fallback for local animated GIFs exceeding the single-frame
    /// `media.image` wire budget (up to host `MAX_FILE_BYTES`, 20 MiB).
    private func fetchOriginalAnimatedViaMediaFile(seq: Int, ref: String) async -> Data? {
        guard let client, client.supportsMediaFile else { return nil }
        let lower = ref.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return nil }
        var offset = 0
        var buffer = Data()
        let maxBytes = 20 * 1024 * 1024
        for _ in 0..<24 {
            guard let payload = try? await client.call(WireProtocol.mMediaFile, params: [
                "key": sessionKey,
                "seq": seq,
                "ref": ref,
                "offset": offset,
                "max_bytes": 1_572_864,
            ]) as? [String: Any],
                  let encoded = payload["data"] as? String,
                  let chunk = Data(base64Encoded: encoded) else {
                return nil
            }
            if buffer.count + chunk.count > maxBytes { return nil }
            buffer.append(chunk)
            let eof = payload["eof"] as? Bool ?? true
            let nextOffset = payload["next_offset"] as? Int ?? (offset + chunk.count)
            if eof || chunk.isEmpty || nextOffset <= offset {
                break
            }
            offset = nextOffset
        }
        guard !buffer.isEmpty, AnimatedImageData.isAnimated(buffer) else { return nil }
        return buffer
    }

    private func requestImageData(seq: Int, ref: String, tier: ChatImageTier) async -> RawOutcome {
        if let fetcher {
            let started = Date()
            do {
                let payload = try await fetcher(seq, ref, tier)
                ChatNetworkConditions.shared.record(bytes: payload.data.count, seconds: Date().timeIntervalSince(started))
                let returnedMime = payload.mime.lowercased()
                let looksLikeGifRef = ref.lowercased().contains(".gif")
                let needsFullAnimatedFile = (payload.hostFlaggedAnimated || looksLikeGifRef)
                    && returnedMime != "image/gif"
                    && !AnimatedImageData.isAnimated(payload.data)
                return .data(payload.data, needsFullAnimatedFile: needsFullAnimatedFile)
            } catch let error as RemoteCallError where error.code == WireProtocol.eNotFound {
                failedRefs.insert("\(seq)|\(ref)")
                renderedCache.removeAll(keepingCapacity: true)
                revision &+= 1
                return .missing
            } catch {
                return .failed
            }
        }
        guard let client, client.supportsMediaImage else { return .failed }
        let started = Date()
        let payload: Any
        do {
            payload = try await client.call(WireProtocol.mMediaImage, params: [
                "key": sessionKey,
                "seq": seq,
                "ref": ref,
                "max_px": tier.maxPixels,
                "quality": tier.quality,
            ])
        } catch let error as RemoteCallError where error.code == WireProtocol.eNotFound {
            failedRefs.insert("\(seq)|\(ref)")
            renderedCache.removeAll(keepingCapacity: true)
            revision &+= 1
            return .missing
        } catch {
            // Transient transport/disconnect/cancellation error: do not poison
            // `failedRefs`, so bounded retries and revisit recovery can heal it.
            return .failed
        }
        guard let dict = payload as? [String: Any],
              let encoded = dict["data"] as? String,
              let data = Data(base64Encoded: encoded) else {
            failedRefs.insert("\(seq)|\(ref)")
            renderedCache.removeAll(keepingCapacity: true)
            revision &+= 1
            return .failed
        }
        ChatNetworkConditions.shared.record(bytes: data.count, seconds: Date().timeIntervalSince(started))
        let hostFlaggedAnimated = (dict["animated"] as? Bool == true)
        let returnedMime = (dict["mime"] as? String)?.lowercased() ?? ""
        let looksLikeGifRef = ref.lowercased().contains(".gif")
        let needsFullAnimatedFile = (hostFlaggedAnimated || looksLikeGifRef)
            && returnedMime != "image/gif"
            && !AnimatedImageData.isAnimated(data)
        return .data(data, needsFullAnimatedFile: needsFullAnimatedFile)
    }

    private func writeDisk(_ data: Data, forKey key: String) {
        diskMisses.remove(key)
        let url = diskURL(key)
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: url, options: .atomic)
    }

    private func writeDiskAsync(_ data: Data, forKey key: String) {
        diskMisses.remove(key)
        let url = diskURL(key)
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: url, options: .atomic)
        }
    }

    private static func hasValidImageHeader(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)
    private static let chatImagesDirectory: URL = AppStorageLocation.cachesDirectory
        .appendingPathComponent("chat-images", isDirectory: true)

    private func cacheKey(seq: Int, ref: String, tier: ChatImageTier) -> String {
        let raw = "\(hostID)\u{1f}\(sessionKey)\u{1f}\(seq)\u{1f}\(ref)\u{1f}\(tier.rawValue)"
        let digest = SHA256.hash(data: Data(raw.utf8))
        var bytes: [UInt8] = []
        bytes.reserveCapacity(64)
        for byte in digest {
            bytes.append(Self.hexDigits[Int(byte >> 4)])
            bytes.append(Self.hexDigits[Int(byte & 0x0F)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func diskURL(_ key: String) -> URL {
        Self.chatImagesDirectory.appendingPathComponent(key)
    }

    /// Decode through ImageIO so large previews never inflate past screen needs.
    private nonisolated static func decodeCGImage(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: ChatImageTier.full.maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func wrapDisplayImage(_ cgImage: CGImage) -> PlatformImage {
        let base = PlatformImage(corralCGImage: cgImage)
        #if canImport(UIKit)
        return base.preparingForDisplay() ?? base
        #else
        return base
        #endif
    }

    private static func decode(_ data: Data) -> PlatformImage? {
        guard let cgImage = decodeCGImage(data) else { return nil }
        return wrapDisplayImage(cgImage)
    }

    private static func cost(of image: PlatformImage) -> Int {
        guard let cgImage = image.corralCGImage else { return 1 }
        return cgImage.bytesPerRow * cgImage.height
    }

    private static func fileExtension(of data: Data) -> String {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if data.starts(with: [0x47, 0x49, 0x46]) { return "gif" }
        return "jpg"
    }
}

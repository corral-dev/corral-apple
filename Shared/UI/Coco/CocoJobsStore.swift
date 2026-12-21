import Foundation
import Observation

/// Lightweight client store for Coco's concurrent background sub-loops (`coco.jobs.*`),
/// proactive updates / deep-links (`coco.thread.events`), and loop-rotation status (`coco.thread.status`).
@MainActor
@Observable
final class CocoJobsStore {
    static let shared = CocoJobsStore()

    private(set) var jobs: [CocoJobRecord] = []
    private(set) var events: [CocoTimelineEvent] = []
    private(set) var threadStatus: CocoThreadStatusResponse?
    private(set) var dismissedProactiveSeq: Int64 = 0
    private(set) var boundHostID: String = ""
    private(set) var isLoading = false
    private(set) var hasLoadedOnce = false
    private(set) var errorMessage: String?

    var activeJobs: [CocoJobRecord] {
        jobs.filter(\.isActive)
    }

    var recentJobs: [CocoJobRecord] {
        jobs.filter { !$0.isActive }
    }

    var unreadProactiveEvents: [CocoTimelineEvent] {
        events
            .filter { $0.isProactiveBannerCandidate && $0.seq > dismissedProactiveSeq }
            .suffix(2)
            .reversed()
    }

    var earlierEvents: [CocoTimelineEvent] {
        events.filter { $0.visibility == "user" }
    }

    var pendingRotatedLoopRuntime: String? {
        guard let loop = threadStatus?.activeLoop, loop.sessionKey == nil else {
            return nil
        }
        return loop.runtime
    }

    private static func dismissedKey(hostID: String) -> String {
        "corral.coco.dismissedProactiveSeq.\(hostID)"
    }

    private init() {}

    func refresh(client: RemoteClient?, hostID: String = "", limit: Int = 30) async {
        guard let client, client.state == .ready else { return }
        if !hostID.isEmpty, boundHostID != hostID {
            boundHostID = hostID
            dismissedProactiveSeq = Int64(UserDefaults.standard.integer(forKey: Self.dismissedKey(hostID: hostID)))
            events = []
            threadStatus = nil
        }
        if isLoading { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let response = try await client.call(
                WireProtocol.mCocoJobsList,
                params: ["limit": limit],
                as: CocoJobsListResponse.self
            )
            jobs = response.jobs
            hasLoadedOnce = true
            errorMessage = nil
        } catch let error as RemoteCallError {
            // Older hosts without `coco.jobs.list` stay quietly empty.
            if error.code == WireProtocol.eNotFound {
                jobs = []
                errorMessage = nil
            } else {
                errorMessage = error.message
            }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }

        // Best-effort sync of canonical events (proactive cards + rotated history).
        do {
            let evResp = try await client.call(
                WireProtocol.mCocoThreadEvents,
                params: ["after_seq": 0, "limit": 80],
                as: CocoThreadEventsResponse.self
            )
            events = evResp.events
        } catch {
            // Keep prior events on transient errors or older hosts.
        }

        // Best-effort sync of active loop status (detects daemon auto-rotation).
        do {
            let statusResp = try await client.call(
                WireProtocol.mCocoThreadStatus,
                params: [:],
                as: CocoThreadStatusResponse.self
            )
            threadStatus = statusResp
        } catch {
            // Keep prior status on transient errors or older hosts.
        }
    }

    func dismissProactive(through seq: Int64) {
        if seq > dismissedProactiveSeq {
            dismissedProactiveSeq = seq
            if !boundHostID.isEmpty {
                UserDefaults.standard.set(Int(seq), forKey: Self.dismissedKey(hostID: boundHostID))
            }
        }
    }

    func dismissAllProactive() {
        if let maxSeq = events.filter(\.isProactiveBannerCandidate).map(\.seq).max() {
            dismissProactive(through: maxSeq)
        }
    }

    @discardableResult
    func cancel(jobID: String, client: RemoteClient?) async -> Bool {
        guard let client, client.state == .ready else { return false }
        do {
            let response = try await client.call(
                WireProtocol.mCocoJobsCancel,
                params: ["job_id": jobID],
                as: CocoJobResponse.self
            )
            if let idx = jobs.firstIndex(where: { $0.jobID == jobID }) {
                jobs[idx] = response.job
            }
            errorMessage = nil
            return true
        } catch let error as RemoteCallError {
            errorMessage = error.message
            return false
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}

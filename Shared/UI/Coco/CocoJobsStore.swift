import Foundation
import Observation

/// Lightweight client store for Coco's concurrent background sub-loops (`coco.jobs.*`)
/// and loop-rotation status (`coco.thread.status`).
@MainActor
@Observable
final class CocoJobsStore {
    static let shared = CocoJobsStore()

    private(set) var jobs: [CocoJobRecord] = []
    private(set) var threadStatus: CocoThreadStatusResponse?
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

    var pendingRotatedLoopRuntime: String? {
        guard let loop = threadStatus?.activeLoop, loop.sessionKey == nil else {
            return nil
        }
        return loop.runtime
    }

    private init() {}

    func refresh(client: RemoteClient?, hostID: String = "", limit: Int = 30) async {
        guard let client, client.state == .ready else { return }
        if !hostID.isEmpty, boundHostID != hostID {
            boundHostID = hostID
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
            if error.code == WireProtocol.eFeatureDisabled {
                jobs = []
                threadStatus = nil
                errorMessage = nil
                return
            }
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

        // Best-effort sync of active loop status (detects daemon auto-rotation).
        do {
            let statusResp = try await client.call(
                WireProtocol.mCocoThreadStatus,
                params: [:],
                as: CocoThreadStatusResponse.self
            )
            threadStatus = statusResp
        } catch let error as RemoteCallError where error.code == WireProtocol.eFeatureDisabled {
            threadStatus = nil
        } catch {
            // Keep prior status on transient errors or older hosts.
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

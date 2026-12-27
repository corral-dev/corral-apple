#if os(iOS)
import SwiftUI

/// Full-screen iPhone/iPad container for Coco. Mirrors Mac's chrome-free
/// surface: inline title, leading close button back to Corral sessions, and
/// trailing Memory sheet button.
struct IOSCocoView: View {
    @Environment(AppModel.self) private var appModel
    let host: HostInfo
    let onClose: () -> Void

    @State private var cocoAgent = CocoAgentSessionStore.shared
    @State private var jobsStore = CocoJobsStore.shared
    @State private var showMemory = false
    @State private var showJobs = false

    var body: some View {
        NavigationStack {
            CocoChatScreen(
                agent: cocoAgent,
                hostIDOverride: host.hostID,
                jobsStore: jobsStore
            )
            .navigationTitle("personal.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if #available(iOS 26.0, *) {
                        Button(role: .close, action: onClose)
                            .tint(.primary)
                            .accessibilityLabel(Text("personal.close"))
                            .accessibilityIdentifier("personal.close")
                    } else {
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                        }
                        .tint(.primary)
                        .accessibilityLabel(Text("personal.close"))
                        .accessibilityIdentifier("personal.close")
                    }
                }
                if !jobsStore.activeJobs.isEmpty {
                    ToolbarItem(placement: .principal) {
                        CocoActiveJobsPill(activeCount: jobsStore.activeJobs.count) {
                            showJobs = true
                        }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showMemory = true
                    } label: {
                        Image(systemName: "brain.head.profile")
                    }
                    .tint(.primary)
                    .accessibilityLabel(Text("coco.memory.title"))
                    .accessibilityIdentifier("coco.memory.open")
                }
            }
        }
        .onAppear {
            cocoAgent.prepareCachedSession(hostID: host.hostID, client: appModel.client)
        }
        .task(id: "\(host.hostID)|\(appModel.connectedHostID ?? "")|\(appModel.connectionState == .connected)|\(appModel.client.map { ObjectIdentifier($0).hashValue } ?? 0)") {
            await cocoAgent.ensureSession(appModel: appModel, feed: nil)
        }
        .task(id: "\(host.hostID)|\(appModel.connectionState == .connected)") {
            while !Task.isCancelled {
                await jobsStore.refresh(client: appModel.client, hostID: host.hostID)
                if let rotatedRuntime = jobsStore.pendingRotatedLoopRuntime {
                    await cocoAgent.handleRotatedLoopIfNeeded(
                        appModel: appModel,
                        feed: nil,
                        preferredRuntime: rotatedRuntime
                    )
                }
                let delay = jobsStore.activeJobs.isEmpty ? 12 : 4
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
        }
        .sheet(isPresented: $showMemory) {
            CocoMemorySheet()
        }
        .sheet(isPresented: $showJobs) {
            CocoJobsSheet(store: jobsStore)
        }
    }
}
#endif

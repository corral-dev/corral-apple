import SwiftUI

/// Clean, chrome-free macOS host wrapper for Coco. Keeps only the title, a
/// discreet Memory sheet button, and a close button returning to Corral's
/// coding workspace (also toggleable via `⌘J`).
struct MacCocoSurface: View {
    @Environment(AppModel.self) private var appModel
    @Environment(HostSessionFeed.self) private var feed: HostSessionFeed?

    let onClose: () -> Void
    var onRequestPair: (() -> Void)? = nil
    var showsCloseButton: Bool = true

    @State private var cocoAgent = CocoAgentSessionStore.shared
    @State private var jobsStore = CocoJobsStore.shared
    @State private var showMemory = false
    @State private var showJobs = false

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            CocoChatScreen(
                agent: cocoAgent,
                jobsStore: jobsStore,
                onRequestPair: onRequestPair
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Palette.pageCanvas)
        .onAppear {
            if let hostID = appModel.selectedHost?.hostID ?? appModel.connectedHostID, !hostID.isEmpty {
                cocoAgent.prepareCachedSession(hostID: hostID, client: appModel.client)
            }
        }
        .task(id: "\(appModel.connectedHostID ?? "")|\(appModel.connectionState == .connected)|\(appModel.client.map { ObjectIdentifier($0).hashValue } ?? 0)") {
            await cocoAgent.ensureSession(appModel: appModel, feed: feed)
        }
        .task(id: "\(appModel.connectedHostID ?? "")|\(appModel.connectionState == .connected)") {
            while !Task.isCancelled {
                let hid = appModel.connectedHostID ?? ""
                await jobsStore.refresh(client: appModel.client, hostID: hid)
                if let rotatedRuntime = jobsStore.pendingRotatedLoopRuntime {
                    await cocoAgent.handleRotatedLoopIfNeeded(
                        appModel: appModel,
                        feed: feed,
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

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text("personal.title")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.inkSecondary)
                .accessibilityAddTraits(.isHeader)
            CocoActiveJobsPill(activeCount: jobsStore.activeJobs.count) {
                showJobs = true
            }
            Spacer(minLength: 0)
            if !appModel.hosts.isEmpty {
                Button {
                    showMemory = true
                } label: {
                    Image(systemName: "brain.head.profile")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.inkSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("coco.memory.title"))
                .help(Text("coco.memory.title"))
                .accessibilityIdentifier("coco.memory.open")
            }
            if showsCloseButton {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.inkSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("personal.close"))
                .help(Text("personal.close"))
                .accessibilityIdentifier("personal.close")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 6)
    }
}

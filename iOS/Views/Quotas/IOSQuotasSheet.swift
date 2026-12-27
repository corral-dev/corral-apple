import SubswapQuotaUI
import SwiftUI

@MainActor
struct IOSQuotasSheet: View {
    let host: HostInfo
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @State private var feed: HostQuotaFeed

    init(host: HostInfo) {
        self.host = host
        _feed = State(initialValue: HostQuotaFeed(host: host))
    }

    var body: some View {
        NavigationStack {
            CorralQuotasContentView(feed: feed, ringSize: 68)
                .navigationTitle("quotas.title")
                .inlineNavigationTitle()
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 1) {
                            Text("quotas.title")
                                .font(.headline)
                            if let updatedAt = feed.updatedAt {
                                TimelineView(.periodic(from: .now, by: 15)) { context in
                                    Text(QuotaTimestampFormatter.label(for: updatedAt, now: context.date))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                        }
                    }
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            Task { await feed.manualRefresh() }
                        } label: {
                            if feed.isRefreshing {
                                ProgressView()
                            } else {
                                Label("quotas.refresh", systemImage: "arrow.clockwise")
                            }
                        }
                        .disabled(feed.isRefreshing)
                        .tint(.primary)
                        .accessibilityLabel(Text("quotas.refresh"))
                    }
                    ToolbarItem(placement: .corralTrailing) {
                        if #available(iOS 26.0, *) {
                            Button(role: .close) {
                                dismiss()
                            }
                            .tint(.primary)
                            .accessibilityLabel(Text("action.dismiss"))
                        } else {
                            Button("action.done") {
                                dismiss()
                            }
                            .tint(.primary)
                        }
                    }
                }
        }
        .task(id: host.hostID) {
            if feed.host.hostID != host.hostID {
                feed.deactivate()
                feed = HostQuotaFeed(host: host)
            }
            await feed.activate(appModel: appModel)
        }
        .onDisappear {
            feed.deactivate()
        }
    }
}

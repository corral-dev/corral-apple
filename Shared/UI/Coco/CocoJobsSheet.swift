import SwiftUI

/// Compact conditional status pill — renders nothing when zero background jobs
/// are active, keeping Coco calm and chrome-free at rest.
struct CocoActiveJobsPill: View {
    let activeCount: Int
    let action: () -> Void

    var body: some View {
        if activeCount > 0 {
            Button(action: action) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(Palette.accent)
                        .frame(width: 6, height: 6)
                    Text(String(format: String(localized: "coco.jobs.pill.running"), activeCount))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Palette.inkPrimary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Palette.accent.opacity(0.12),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("coco.jobs.open")
        }
    }
}

/// Clean sheet showing active and recent background sub-loops spawned by Coco.
struct CocoJobsSheet: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    let store: CocoJobsStore

    init(store: CocoJobsStore = .shared) {
        self.store = store
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("coco.jobs.title")
                    .font(.headline)
                    .foregroundStyle(Palette.inkHeading)
                Spacer(minLength: 0)
                Button("action.done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            contentBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Palette.pageCanvas)
        .frame(minWidth: 460, idealWidth: 500, minHeight: 340, idealHeight: 460)
        .task {
            await store.refresh(client: appModel.client)
        }
        #else
        NavigationStack {
            contentBody
                .navigationTitle("coco.jobs.title")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("action.done") { dismiss() }
                    }
                }
        }
        .task {
            await store.refresh(client: appModel.client)
        }
        #endif
    }

    @ViewBuilder
    private var contentBody: some View {
        if store.jobs.isEmpty {
            ContentUnavailableView(
                "coco.jobs.empty.title",
                systemImage: "checklist",
                description: Text("coco.jobs.empty.body")
            )
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if !store.activeJobs.isEmpty {
                        jobSection("coco.jobs.section.active", items: store.activeJobs)
                    }
                    if !store.recentJobs.isEmpty {
                        jobSection("coco.jobs.section.recent", items: store.recentJobs)
                    }
                }
                .padding(16)
            }
        }
    }

    private func jobSection(_ titleKey: LocalizedStringKey, items: [CocoJobRecord]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(titleKey)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Palette.inkSecondary)
                .padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, job in
                    if index > 0 {
                        Divider().padding(.leading, 12)
                    }
                    jobRow(job)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                }
            }
            .background(
                Palette.elevatedCanvas,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
        }
    }

    private func jobRow(_ job: CocoJobRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                statusDot(for: job.status)
                Text(verbatim: job.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Palette.inkPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if job.isActive {
                    Button("coco.jobs.cancel") {
                        Task { await store.cancel(jobID: job.jobID, client: appModel.client) }
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)
                    .foregroundStyle(Palette.danger)
                }
            }
            if let progress = job.progressText, !progress.isEmpty, job.isActive {
                Text(verbatim: progress)
                    .font(.caption)
                    .foregroundStyle(Palette.inkSecondary)
            }
            if let summary = job.resultSummary, !summary.isEmpty {
                Text(verbatim: summary)
                    .font(.caption)
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(4)
                    .textSelection(.enabled)
            }
            HStack(spacing: 8) {
                Text(verbatim: job.status.rawValue)
                    .font(.caption2)
                    .foregroundStyle(Palette.inkSecondary)
                if let runtime = job.runtime, !runtime.isEmpty {
                    Text(verbatim: runtime)
                        .font(.caption2.monospaced())
                        .foregroundStyle(Palette.inkSecondary)
                }
                Spacer(minLength: 0)
                Text(Date(timeIntervalSince1970: TimeInterval(job.createdAtMs) / 1000), style: .relative)
                    .font(.caption2)
                    .foregroundStyle(Palette.inkSecondary)
            }
        }
    }

    private func statusDot(for status: CocoJobStatus) -> some View {
        let color: Color = switch status {
        case .queued, .running: Palette.accent
        case .completed: .green
        case .failed: Palette.danger
        case .canceled: Palette.inkSecondary
        }
        return Circle()
            .fill(color)
            .frame(width: 7, height: 7)
    }
}

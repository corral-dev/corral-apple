import AppKit
import SwiftUI

/// Right-hand lazy Inspector drawer for the selected Workflow node.
struct MacWorkflowInspectorView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case summary
        case session

        var id: String { rawValue }
    }

    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    let detail: HostWorkflowDetail
    let node: WorkflowNodeSummary
    let sessionFeed: HostSessionFeed?
    let isReadonly: Bool
    var onOpenSession: (String) -> Void

    private var visibleRuntime: String? {
        guard let runtime = node.effectiveRuntime,
              sessionFeed?.listStore.installedRuntimeIDs?.contains(runtime.lowercased()) == true else { return nil }
        return runtime
    }

    @State private var selectedTab: Tab = .summary
    @State private var copiedOutput = false
    @State private var copiedSession = false
    @State private var copyOutputResetToken = 0
    @State private var copySessionResetToken = 0

    private var matchingSession: SessionSummary? {
        guard let sessionRef = node.sessionRef else { return nil }
        return sessionFeed?.listStore.session(for: sessionRef)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if node.sessionRef != nil {
                Picker("workflows.inspector.tab", selection: $selectedTab) {
                    Text("workflows.inspector.summary").tag(Tab.summary)
                    Text("workflows.inspector.session").tag(Tab.session)
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .labelsHidden()
                .interfacePadding(.horizontal, Space.base)
                .interfacePadding(.vertical, 10)
                Divider()
            }
            content
            if hasFooterActions {
                Divider()
                footerActions
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.windowBackgroundColor))
        .onChange(of: node.nodeID) { _, _ in
            selectedTab = .summary
            copiedOutput = false
            copiedSession = false
        }
        .task(id: copyOutputResetToken) {
            guard copyOutputResetToken > 0 else { return }
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            copiedOutput = false
        }
        .task(id: copySessionResetToken) {
            guard copySessionResetToken > 0 else { return }
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            copiedSession = false
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8 * interfaceScale) {
            HStack(alignment: .top, spacing: 10 * interfaceScale) {
                inspectorBadge
                VStack(alignment: .leading, spacing: 4 * interfaceScale) {
                    Text(verbatim: node.role)
                        .interfaceFont(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6 * interfaceScale) {
                        statusPill
                        if let dur = MacWorkflowFormatting.durationText(milliseconds: node.durationMs) {
                            Text(verbatim: dur)
                                .interfaceFont(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if node.attempt > 1 {
                            Text("workflows.inspector.attempt \(node.attempt)")
                                .interfaceFont(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 4)
                Button {
                    Task { await detail.selectNode(nil) }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .help(Text("workflows.inspector.close"))
                .accessibilityLabel(Text("workflows.inspector.close"))
            }
        }
        .interfacePadding(.horizontal, Space.base)
        .interfacePadding(.vertical, 12)
    }

    @ViewBuilder
    private var inspectorBadge: some View {
        if node.kind == "agent", let runtime = visibleRuntime {
            RuntimeBadge(runtimeID: runtime, size: 28)
        } else {
            let symbol = switch node.nodeType {
            case "group": "square.stack.3d.up.fill"
            default:
                switch node.kind {
                case "shell": "terminal"
                case "llm": "sparkles"
                default: "cpu"
                }
            }
            RoundedRectangle(cornerRadius: Radius.sm * interfaceScale, style: .continuous)
                .fill(Color(.secondarySystemFill))
                .interfaceFrame(width: 28, height: 28)
                .overlay {
                    Image(systemName: symbol)
                        .interfaceFont(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(node.nodeType == "group" ? Palette.accent : .secondary)
                }
                .accessibilityHidden(true)
        }
    }

    private var statusPill: some View {
        let dotColor = MacWorkflowFormatting.statusColor(node.status)
        let textColor = MacWorkflowFormatting.statusTextColor(node.status, colorScheme: colorScheme)
        let bgColor = MacWorkflowFormatting.statusTintBackground(node.status, colorScheme: colorScheme)
        return HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 6.5, height: 6.5)
            Text(verbatim: MacWorkflowFormatting.localizedStatusText(node.status))
                .interfaceFont(.system(size: 11, weight: .semibold))
                .foregroundStyle(textColor)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(bgColor, in: Capsule())
        .fixedSize()
    }

    @ViewBuilder
    private var content: some View {
        if selectedTab == .session, let sessionRef = node.sessionRef {
            sessionContent(sessionRef: sessionRef)
        } else {
            summaryContent
        }
    }

    private var summaryContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.md * interfaceScale) {
                if node.degraded, let reason = node.degradedReason {
                    calloutCard(
                        title: Text("workflows.inspector.degraded"),
                        systemImage: "arrow.triangle.branch",
                        accent: MacWorkflowFormatting.waitingTextColor(colorScheme: colorScheme),
                        background: Palette.attentionWaiting.opacity(colorScheme == .dark ? 0.14 : 0.10),
                        border: Palette.attentionWaiting.opacity(0.32),
                        bodyText: reason
                    )
                }

                if let err = node.error {
                    calloutCard(
                        title: Text(verbatim: err.code),
                        systemImage: "xmark.octagon.fill",
                        accent: Palette.danger,
                        background: Palette.danger.opacity(colorScheme == .dark ? 0.14 : 0.08),
                        border: Palette.danger.opacity(0.30),
                        bodyText: err.message
                    )
                }

                if let note = node.progressNote, !note.isEmpty, node.error == nil {
                    calloutCard(
                        title: Text("workflows.inspector.progress"),
                        systemImage: "info.circle",
                        accent: .secondary,
                        background: cardFill,
                        border: cardBorder,
                        bodyText: note
                    )
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("workflows.inspector.details")
                        .interfaceFont(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 2)
                    metadataCard
                }

                outputSection
            }
            .interfacePadding(.all, Space.base)
        }
    }

    private func calloutCard(
        title: Text,
        systemImage: String,
        accent: Color,
        background: Color,
        border: Color,
        bodyText: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label {
                title
            } icon: {
                Image(systemName: systemImage)
            }
            .interfaceFont(.caption.weight(.semibold))
            .foregroundStyle(accent)
            Text(verbatim: bodyText)
                .interfaceFont(.caption)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                .strokeBorder(border, lineWidth: 1)
        )
    }

    private struct MetadataEntry: Identifiable {
        let id: String
        let label: String
        let value: String
        let isMonospaced: Bool
        let runtimeID: String?
    }

    private var metadataEntries: [MetadataEntry] {
        var entries: [MetadataEntry] = [
            MetadataEntry(
                id: "kind",
                label: String(localized: "workflows.field.kind"),
                value: node.kind,
                isMonospaced: false,
                runtimeID: nil
            ),
        ]
        if let stepKey = node.stepKey, !stepKey.isEmpty {
            entries.append(MetadataEntry(
                id: "step_key",
                label: String(localized: "workflows.field.step_key"),
                value: stepKey,
                isMonospaced: true,
                runtimeID: nil
            ))
        }
        if let dur = MacWorkflowFormatting.durationText(milliseconds: node.durationMs) {
            entries.append(MetadataEntry(
                id: "duration",
                label: String(localized: "workflows.field.duration"),
                value: dur,
                isMonospaced: true,
                runtimeID: nil
            ))
        }
        if node.attempt > 0 {
            entries.append(MetadataEntry(
                id: "attempt",
                label: String(localized: "workflows.field.attempts"),
                value: "\(node.attempt)",
                isMonospaced: true,
                runtimeID: nil
            ))
        }
        if let cap = node.requested?.capability, !cap.isEmpty {
            entries.append(MetadataEntry(
                id: "capability",
                label: String(localized: "workflows.field.capability"),
                value: cap,
                isMonospaced: true,
                runtimeID: nil
            ))
        }
        if let resolved = node.resolved?.targetID, !resolved.isEmpty,
           node.effectiveRuntime == nil || visibleRuntime != nil {
            entries.append(MetadataEntry(
                id: "resolved",
                label: String(localized: "workflows.field.resolved_target"),
                value: resolved,
                isMonospaced: true,
                runtimeID: nil
            ))
        }
        if let runtime = visibleRuntime {
            entries.append(MetadataEntry(
                id: "runtime",
                label: String(localized: "workflows.field.runtime"),
                value: Palette.runtimeDisplayName(runtime),
                isMonospaced: false,
                runtimeID: runtime
            ))
        }
        if let model = node.effectiveModel, !model.isEmpty {
            entries.append(MetadataEntry(
                id: "model",
                label: String(localized: "workflows.field.model"),
                value: model,
                isMonospaced: true,
                runtimeID: nil
            ))
        }
        if let worktree = detail.stepDetail?.node.worktreePath ?? node.worktreePath, !worktree.isEmpty {
            entries.append(MetadataEntry(
                id: "worktree",
                label: String(localized: "workflows.field.worktree"),
                value: worktree,
                isMonospaced: true,
                runtimeID: nil
            ))
        }
        return entries
    }

    private var cardFill: Color {
        colorScheme == .dark
            ? Color(.secondarySystemGroupedBackground)
            : Color(.controlBackgroundColor)
    }

    private var cardBorder: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.10)
            : Color.black.opacity(0.08)
    }

    private var metadataCard: some View {
        let rows = metadataEntries
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, entry in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(verbatim: entry.label)
                        .interfaceFont(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 8)
                    HStack(spacing: 5) {
                        if let runtimeID = entry.runtimeID, Palette.runtimeLogoName(runtimeID) != nil {
                            RuntimeGlyph(runtimeID: runtimeID, size: 13)
                        }
                        Text(verbatim: entry.value)
                            .font(entry.isMonospaced
                                ? .system(size: 11.5 * interfaceScale, weight: .medium, design: .monospaced)
                                : .system(size: 12 * interfaceScale, weight: .medium))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.trailing)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .help(Text(verbatim: entry.value))

                if index < rows.count - 1 {
                    Divider()
                        .opacity(0.55)
                        .padding(.leading, 12)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardFill, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                .strokeBorder(cardBorder, lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private var outputSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("workflows.inspector.output")
                    .interfaceFont(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 2)
                Spacer()
                if let preview = detail.stepDetail?.outputPreview, !preview.isEmpty {
                    Button {
                        PlatformPasteboard.copy(preview)
                        copiedOutput = true
                        copyOutputResetToken &+= 1
                    } label: {
                        Label(
                            copiedOutput ? "action.copied" : "action.copy",
                            systemImage: copiedOutput ? "checkmark" : "doc.on.doc"
                        )
                        .interfaceFont(.caption.weight(.medium))
                        .foregroundStyle(copiedOutput ? Palette.sessionProject() : Palette.accent)
                    }
                    .buttonStyle(.borderless)
                    .animation(.easeInOut(duration: 0.15), value: copiedOutput)
                }
            }

            if detail.isLoadingDetail {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 16)
                    .background(cardFill, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                            .strokeBorder(cardBorder, lineWidth: 0.5)
                    )
            } else if let err = detail.detailError {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: err)
                        .interfaceFont(.caption)
                        .foregroundStyle(Palette.danger)
                    Button("action.retry") {
                        Task { await detail.selectNode(node.nodeID) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(cardFill, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                        .strokeBorder(cardBorder, lineWidth: 0.5)
                )
            } else if let preview = detail.stepDetail?.outputPreview, !preview.isEmpty {
                let codeBg = colorScheme == .dark
                    ? Color(red: 0.110, green: 0.118, blue: 0.133)
                    : Color(.textBackgroundColor)
                ScrollView(.vertical) {
                    Text(verbatim: preview)
                        .font(.system(size: 11.5, design: .monospaced))
                        .lineSpacing(2.5)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .frame(maxWidth: .infinity, maxHeight: 260, alignment: .topLeading)
                .background(codeBg, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                        .strokeBorder(cardBorder, lineWidth: 0.5)
                )
                if detail.stepDetail?.outputTruncated == true {
                    Text("workflows.inspector.output_truncated")
                        .interfaceFont(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 2)
                }
            } else {
                Text("workflows.inspector.no_output")
                    .interfaceFont(.caption)
                    .foregroundStyle(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(cardFill, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                            .strokeBorder(cardBorder, lineWidth: 0.5)
                    )
            }
        }
    }

    private func sessionContent(sessionRef: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.md * interfaceScale) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("workflows.inspector.session_ref")
                            .interfaceFont(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            PlatformPasteboard.copy(sessionRef)
                            copiedSession = true
                            copySessionResetToken &+= 1
                        } label: {
                            Label(
                                copiedSession ? "action.copied" : "action.copy",
                                systemImage: copiedSession ? "checkmark" : "doc.on.doc"
                            )
                            .interfaceFont(.caption.weight(.medium))
                            .foregroundStyle(copiedSession ? Palette.sessionProject() : Palette.accent)
                        }
                        .buttonStyle(.borderless)
                        .animation(.easeInOut(duration: 0.15), value: copiedSession)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: sessionRef)
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .textSelection(.enabled)
                        if let ka = node.keepaliveName, !ka.isEmpty, ka != sessionRef {
                            Text(verbatim: ka)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(cardFill, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                            .strokeBorder(cardBorder, lineWidth: 0.5)
                    )
                }
            }
            .interfacePadding(.all, Space.base)
        }
    }

    private var canResumeFromStep: Bool {
        !isReadonly && (node.stepKey?.isEmpty == false)
    }

    private var hasFooterActions: Bool {
        canResumeFromStep || (node.sessionRef != nil && matchingSession != nil)
    }

    private var footerActions: some View {
        VStack(spacing: 8 * interfaceScale) {
            if let sessionRef = node.sessionRef, matchingSession != nil {
                Button {
                    onOpenSession(sessionRef)
                } label: {
                    Label("workflows.inspector.open_in_sessions", systemImage: "arrow.up.right.square")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            if canResumeFromStep, let stepKey = node.stepKey {
                if node.status == "failed" || node.status == "blocked" || node.status == "cancelled" {
                    Button {
                        Task { await detail.controlWorkflow(action: "resume_from_step", stepKey: stepKey) }
                    } label: {
                        Label("workflows.action.resume_from_step", systemImage: "arrow.counterclockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button {
                        Task { await detail.controlWorkflow(action: "resume_from_step", stepKey: stepKey) }
                    } label: {
                        Label("workflows.action.resume_from_step", systemImage: "arrow.counterclockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .controlSize(.regular)
        .interfacePadding(.horizontal, Space.base)
        .interfacePadding(.vertical, 12)
    }
}

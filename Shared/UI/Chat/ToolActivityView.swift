import SwiftUI

/// Compact summary capsule that opens tool details in a native popover on the
/// Mac and a large dismissible detail sheet on iPhone.
/// Consecutive tool-only turns merge into one card; bodies load on demand.
struct ToolActivityView: View, Equatable {
    let tools: [ToolCall]
    let sourceSeqs: [Int]
    let runtimeID: String?
    /// Detail fetch goes through this closure so the view never owns a store.
    /// `nil` (previews, fixtures) means details stay as provided.
    var onNeedDetails: (([Int]) async -> [ToolCall]?)? = nil
    /// Identity of the detail source for equality: a replaced source must
    /// re-resolve even when `tools` are identical.
    var detailSourceID: ObjectIdentifier? = nil
    /// Explicit style inputs instead of environment (see MessageBubbleView):
    /// row equality must cover every dynamic input.
    var interfaceScale: CGFloat = 1
    var sessionTextScale: CGFloat = SessionTextSize.default.scale
    var colorScheme: ColorScheme = .light

    static func == (lhs: ToolActivityView, rhs: ToolActivityView) -> Bool {
        lhs.tools == rhs.tools
            && lhs.sourceSeqs == rhs.sourceSeqs
            && lhs.runtimeID == rhs.runtimeID
            && lhs.detailSourceID == rhs.detailSourceID
            && lhs.interfaceScale == rhs.interfaceScale
            && lhs.sessionTextScale == rhs.sessionTextScale
            && lhs.colorScheme == rhs.colorScheme
    }

    @State private var showDetail = false
    @State private var detailTools: [ToolCall]
    @State private var isLoadingDetail = false
    @State private var detailError: String?
    #if os(macOS)
    @State private var selectedToolID: String?
    #else
    @State private var navigationPath: [String] = []
    #endif

    init(
        tools: [ToolCall],
        sourceSeqs: [Int],
        runtimeID: String?,
        onNeedDetails: (([Int]) async -> [ToolCall]?)? = nil,
        detailSourceID: ObjectIdentifier? = nil,
        interfaceScale: CGFloat = 1,
        sessionTextScale: CGFloat = SessionTextSize.default.scale,
        colorScheme: ColorScheme = .light
    ) {
        self.tools = tools
        self.sourceSeqs = sourceSeqs
        self.runtimeID = runtimeID
        self.onNeedDetails = onNeedDetails
        self.detailSourceID = detailSourceID
        self.interfaceScale = interfaceScale
        self.sessionTextScale = sessionTextScale
        self.colorScheme = colorScheme
        _detailTools = State(initialValue: tools)
    }

    var body: some View {
        #if DEBUG
        let _ = SwitchBodyCounters.toolBodies &+= 1
        #endif
        #if os(macOS)
        popoverBody
        #else
        sheetBody
        #endif
    }

    private func tool(for id: String) -> ToolCall? {
        detailTools.first(where: { $0.id == id }) ?? tools.first(where: { $0.id == id })
    }

    #if os(macOS)
    /// The capsule never changes size and the conversation never changes height:
    /// details float above it, and an outside click or Esc closes them.
    private var popoverBody: some View {
        HStack(spacing: 0) {
            Button {
                showDetail.toggle()
            } label: {
                summaryCapsule(isOpen: showDetail)
            }
            .buttonStyle(.borderless)
            // Hierarchical label styles must resolve from neutral ink, not the app accent.
            .tint(Palette.inkPrimary)
            .accessibilityHint(Text("chat.agent_activity.open_hint"))
            // Bodies start loading on hover so tapping an action usually opens immediately.
            .onHover { hovering in
                if hovering { Task { await loadDetailsIfNeeded() } }
            }
            // A fixed-width popover beside the capsule only grows vertically around
            // it; above/below placement flips edges when the height changes.
            .popover(isPresented: $showDetail, arrowEdge: .trailing) {
                detailPopover
                    .environment(\.sessionTextScale, sessionTextScale)
            }
            Spacer(minLength: 0)
        }
        .onChange(of: showDetail) { _, isOpen in
            if !isOpen {
                selectedToolID = nil
            }
        }
        .onChange(of: tools) { _, newTools in
            if !showDetail {
                detailTools = newTools
            }
        }
        #if DEBUG
        .task { await openForInspectionIfRequested() }
        #endif
    }

    private var detailPopover: some View {
        let selectedTool = selectedToolID.flatMap { tool(for: $0) }
        return VStack(alignment: .leading, spacing: 0) {
            popoverHeader(selectedTool: selectedTool)
            Divider()
            if let selectedTool {
                ScrollView {
                    ToolDetailView(
                        tool: selectedTool,
                        isLoadingDetail: isLoadingDetail,
                        detailError: detailError,
                        isGrouped: true,
                        onRetry: { Task { await loadDetailsIfNeeded() } }
                    )
                    .interfacePadding(.horizontal, Space.base)
                    .interfacePadding(.vertical, Space.md)
                }
                .nativeOverlayScrollers()
                .scrollBounceBehavior(.basedOnSize)
                .interfaceFrame(maxHeight: Metrics.popoverMaxHeight)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(detailTools.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { Divider() }
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    selectedToolID = item.id
                                }
                                Task { await loadDetailsIfNeeded() }
                            } label: {
                                ToolCardView(tool: item, isGrouped: true)
                                    .interfacePadding(.vertical, Space.md)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .nativeOverlayScrollers()
                    .interfacePadding(.horizontal, Space.base)
                }
                .scrollBounceBehavior(.basedOnSize)
                // The scroll view's ideal height is its content: short groups hug their
                // rows from the first frame and long ones scroll inside the cap.
                .interfaceFrame(maxHeight: Metrics.popoverMaxHeight)
            }
        }
        .interfaceFrame(width: Metrics.popoverWidth)
        .task { await loadDetailsIfNeeded() }
    }

    @ViewBuilder
    private func popoverHeader(selectedTool: ToolCall?) -> some View {
        HStack(spacing: Metrics.itemSpacing * interfaceScale) {
            if let selectedTool {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        selectedToolID = nil
                    }
                } label: {
                    HStack(spacing: 4 * interfaceScale) {
                        Image(systemName: "chevron.left")
                            .interfaceFont(.caption.weight(.semibold))
                        Text("chat.agent_activity")
                            .interfaceFont(.subheadline)
                    }
                    .foregroundStyle(Palette.inkSecondary)
                }
                .buttonStyle(.borderless)
                .tint(Palette.inkSecondary)

                Spacer(minLength: 0)

                Text(selectedTool.name.isEmpty ? selectedTool.kind : selectedTool.name)
                    .interfaceFont(.headline)
                    .foregroundStyle(Palette.inkHeading)
                    .lineLimit(1)
            } else {
                Image(systemName: "wrench.and.screwdriver")
                    .foregroundStyle(.secondary)
                Text("chat.agent_activity")
                    .interfaceFont(.headline)
                Text("chat.tools_count \(detailTools.count)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer(minLength: 0)
            }
        }
        .interfacePadding(.horizontal, Space.base)
        .interfacePadding(.vertical, Space.md)
    }

    #if DEBUG
    /// Debug window inspection opens one group's popover without pointer input.
    private func openForInspectionIfRequested() async {
        guard ProcessInfo.processInfo.arguments.contains("-CorralInspectToolActivity"),
              let sequence = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_TOOL_SEQ"].flatMap(Int.init),
              sourceSeqs.contains(sequence) else { return }
        try? await Task.sleep(for: .seconds(2))
        showDetail = true
        if let rawIndex = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_TOOL_INDEX"],
           let index = Int(rawIndex),
           detailTools.indices.contains(index) {
            try? await Task.sleep(for: .milliseconds(400))
            selectedToolID = detailTools[index].id
        }
    }
    #endif
    #else
    private var sheetBody: some View {
        Button {
            showDetail = true
        } label: {
            summaryLabel
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityHint(Text("chat.agent_activity.open_hint"))
        .sheet(isPresented: $showDetail) {
            NavigationStack(path: $navigationPath) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Space.sm * interfaceScale) {
                        ForEach(detailTools) { item in
                            NavigationLink(value: item.id) {
                                ToolCardView(tool: item)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .interfacePadding(.horizontal, Space.base)
                    .interfacePadding(.vertical, Space.md)
                }
                .background(Palette.pageCanvas)
                .navigationTitle("chat.agent_activity")
                .inlineNavigationTitle()
                .toolbar { closeToolbarItem }
                .navigationDestination(for: String.self) { toolID in
                    if let selectedTool = tool(for: toolID) {
                        ScrollView {
                            ToolDetailView(
                                tool: selectedTool,
                                isLoadingDetail: isLoadingDetail,
                                detailError: detailError,
                                onRetry: { Task { await loadDetailsIfNeeded() } }
                            )
                            .interfacePadding(.horizontal, Space.base)
                            .interfacePadding(.vertical, Space.md)
                        }
                        .background(Palette.pageCanvas)
                        .navigationTitle(selectedTool.name.isEmpty ? selectedTool.kind : selectedTool.name)
                        .inlineNavigationTitle()
                        .toolbar { closeToolbarItem }
                        .task(id: toolID) {
                            await loadDetailsIfNeeded()
                        }
                    }
                }
                .task(id: showDetail) {
                    guard showDetail else { return }
                    await loadDetailsIfNeeded()
                }
            }
            .environment(\.sessionTextScale, sessionTextScale)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .presentationContentInteraction(.scrolls)
            .interactiveDismissDisabled(false)
        }
        .onChange(of: showDetail) { _, isOpen in
            if !isOpen {
                navigationPath = []
            }
        }
        .onChange(of: tools) { _, newTools in
            if !showDetail {
                detailTools = newTools
            }
        }
    }

    @ToolbarContentBuilder
    private var closeToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .corralTrailing) {
            if #available(iOS 26.0, macOS 26.0, *) {
                Button(role: .close) {
                    showDetail = false
                }
                .tint(.primary)
            } else {
                Button("action.dismiss", systemImage: "xmark") {
                    showDetail = false
                }
                .labelStyle(.iconOnly)
                .tint(.primary)
            }
        }
    }
    #endif

    private func loadDetailsIfNeeded() async {
        // Hover prefetch and presentation share one request.
        guard !isLoadingDetail else { return }
        detailError = nil
        guard let onNeedDetails else { return }
        let needsFetch = detailTools.contains(where: \.needsDetailFetch)
        guard needsFetch else { return }
        isLoadingDetail = true
        defer { isLoadingDetail = false }
        if let fetched = await onNeedDetails(sourceSeqs), !fetched.isEmpty {
            detailTools = fetched
            if fetched.contains(where: \.needsDetailFetch) {
                detailError = String(localized: String.LocalizationValue("chat.tool.detail_unavailable"))
            }
        } else {
            detailError = String(localized: String.LocalizationValue("chat.tool.detail_unavailable"))
        }
    }

    /// Metadata hugs its content while messages fill the column, so a run of tool
    /// turns can never read as another wall of assistant bubbles.
    private var summaryLabel: some View {
        HStack(spacing: 0) {
            summaryCapsule(isOpen: false)
            Spacer(minLength: 0)
        }
        // Visual pill stays compact; on iPhone the row keeps a full 44pt target.
        .interfaceFrame(minHeight: Metrics.rowMinHeight)
        .contentShape(Rectangle())
    }

    private func summaryCapsule(isOpen: Bool) -> some View {
        let border = Palette.inkPrimary.opacity(colorScheme == .dark ? 0.10 : 0.065)
        return HStack(spacing: Metrics.itemSpacing * interfaceScale) {
            summaryMetadata

            Image(systemName: "chevron.right")
                .interfaceFont(.caption2.weight(.semibold))
                .foregroundStyle(Palette.inkTertiary)
        }
        .interfacePadding(.horizontal, Metrics.horizontalPadding)
        .interfacePadding(.vertical, Metrics.verticalPadding)
        .background(Palette.assistantBubble, in: Capsule(style: .continuous))
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(border, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .overlay {
            // The open popover's source stays visibly attached to it.
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(isOpen ? 0.08 : 0))
                .allowsHitTesting(false)
        }
        .contentShape(Capsule(style: .continuous))
    }

    private var summaryMetadata: some View {
        HStack(spacing: Metrics.itemSpacing * interfaceScale) {
            Image(systemName: "wrench.and.screwdriver")
                .interfaceFont(.caption2)
                .foregroundStyle(Palette.inkTertiary)
            Text("chat.agent_activity")
                .sessionFont(.toolMeta)
                .foregroundStyle(Palette.inkSecondary)
            Text("chat.tools_count \(tools.count)")
                .sessionFont(.toolMeta)
                .foregroundStyle(Palette.inkTertiary)
                .monospacedDigit()
        }
    }

    private enum Metrics {
        #if os(macOS)
        static let itemSpacing: CGFloat = 6
        static let horizontalPadding: CGFloat = 10
        static let verticalPadding: CGFloat = 3
        static let rowMinHeight: CGFloat = 0
        static let popoverWidth: CGFloat = 600
        static let popoverMaxHeight: CGFloat = 560
        #else
        static let itemSpacing = Space.sm
        static let horizontalPadding = Space.md
        static let verticalPadding = Space.sm
        static let rowMinHeight = TouchTarget.minimum
        #endif
    }
}

#if DEBUG && os(iOS)
import SwiftTerm
import SwiftUI

private struct InspectionRect: Codable, Equatable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init(_ rect: CGRect) {
        x = (Double(rect.origin.x) * 100).rounded() / 100
        y = (Double(rect.origin.y) * 100).rounded() / 100
        width = (Double(rect.size.width) * 100).rounded() / 100
        height = (Double(rect.size.height) * 100).rounded() / 100
    }
}

private struct SessionListGeometrySnapshot: Codable {
    var divider: InspectionRect?
    var sections: [String: [String: InspectionRect]] = [:]
}

/// Offline `#if DEBUG` fixture rendering the production `SessionListSectionHeader`,
/// `SessionDateDisclosureStyle`, `SessionListLayout`, and `SessionListItem` inside
/// a `.plain` `List` so XCUITests verify trailing count placement, long-title truncation,
/// and sticky-header vertical centering without a live host.
struct SessionListLayoutInspection: View {
    private struct FixtureSection: Identifiable {
        let id: String
        let title: String
        let isSmart: Bool
        let defaultExpanded: Bool
        let statusMarker: SessionPresentation.StatusMarker?
        let sessionCount: Int
    }

    private let fixtureSections: [FixtureSection] = [
        FixtureSection(
            id: "smart-long",
            title: "Corral 客户端与 TUI · 移动端与运行状态修复及长标题截断验证",
            isSmart: true,
            defaultExpanded: true,
            statusMarker: nil,
            sessionCount: 6
        ),
        FixtureSection(
            id: "smart-short",
            title: "Pi 模型配置",
            isSmart: true,
            defaultExpanded: true,
            statusMarker: nil,
            sessionCount: 5
        ),
        FixtureSection(
            id: "smart-collapsed",
            title: "OpenInput 手机麦克风",
            isSmart: true,
            defaultExpanded: false,
            statusMarker: .working,
            sessionCount: 4
        ),
        FixtureSection(
            id: "today",
            title: "Today",
            isSmart: false,
            defaultExpanded: true,
            statusMarker: nil,
            sessionCount: 5
        ),
    ]

    @State private var expandedIDs: Set<String> = ["smart-long", "smart-short", "today"]
    @State private var snapshot = SessionListGeometrySnapshot()

    private var snapshotJSON: String {
        guard let data = try? JSONEncoder().encode(snapshot),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: Space.sm) {
                    Text("Smart")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Palette.accent.opacity(0.16)))
                    Text("All")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Space.base)
                .padding(.vertical, Space.sm)

                Divider()
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { rect in
                        snapshot.divider = InspectionRect(rect)
                    }

                List {
                    ForEach(fixtureSections) { section in
                        let isExpanded = Binding(
                            get: { expandedIDs.contains(section.id) },
                            set: { next in
                                if next { expandedIDs.insert(section.id) }
                                else { expandedIDs.remove(section.id) }
                            }
                        )
                        Section {
                            if expandedIDs.contains(section.id) {
                                ForEach(0..<section.sessionCount, id: \.self) { idx in
                                    let session = SessionSummary(
                                        key: "fixture:\(section.id):\(idx)",
                                        runtime: idx.isMultiple(of: 2) ? "antigravity" : "claude",
                                        title: "Fixture session \(idx + 1) in \(section.id)",
                                        cwd: "/fixture/Corral",
                                        mtime: 1_797_200_000 - Double(idx * 60),
                                        live: idx == 0
                                    )
                                    SessionListItem(
                                        session: session,
                                        onPin: nil,
                                        onStop: {},
                                        onDelete: { _ in }
                                    )
                                }
                            }
                        } header: {
                            SessionListSectionHeader(
                                sectionID: section.id,
                                title: section.title,
                                count: "\(section.sessionCount)",
                                isSmartSection: section.isSmart,
                                statusMarker: section.statusMarker,
                                isExpanded: isExpanded,
                                geometryProbe: SessionSectionHeaderGeometryProbe { part, rect in
                                    var map = snapshot.sections[section.id] ?? [:]
                                    let next = InspectionRect(rect)
                                    if map[part] != next {
                                        map[part] = next
                                        snapshot.sections[section.id] = map
                                    }
                                }
                            )
                            .textCase(nil)
                        }
                        .listSectionSeparator(.hidden, edges: .bottom)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .contentMargins(.top, Space.sm, for: .scrollContent)
                .listSectionSpacing(Space.md)
                .environment(\.defaultMinListHeaderHeight, SessionListLayout.sectionHeaderHeight)
                .accessibilityIdentifier("inspection.session_list")
            }
            .background(Palette.pageCanvas.ignoresSafeArea())
            .navigationTitle("dev")
            .navigationBarTitleDisplayMode(.inline)
            .overlay(alignment: .topTrailing) {
                Text("metrics")
                    .font(.system(size: 1))
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("inspection.geometry_json")
                    .accessibilityValue(snapshotJSON)
            }
        }
    }
}

/// Offline `#if DEBUG` fixture projecting a real `SessionListStore` over date
/// sections (pinned, Today, Yesterday, weekday offsets 2...6, Earlier) and
/// rendering production section headers and rows. Waiting rows appear as
/// yellow markers inside Pinned/Today with no separate waiting section.
struct SessionDateGroupsInspection: View {
    @State private var store: SessionListStore = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 14, hour: 12))
            ?? Date(timeIntervalSince1970: 1_792_000_000)
        let store = SessionListStore(now: { now }, calendar: { calendar })
        let start = calendar.startOfDay(for: now)

        func mtime(daysAgo: Int) -> Double {
            let day = calendar.date(byAdding: .day, value: -daysAgo, to: start) ?? start
            let noon = calendar.date(byAdding: .hour, value: 12, to: day) ?? day
            return noon.timeIntervalSince1970
        }

        func row(
            _ key: String,
            _ title: String,
            _ mtime: Double,
            runtime: String = "claude",
            attention: AttentionKind = .none,
            pinned: Bool = false,
            marker: String? = nil
        ) -> SessionSummary {
            SessionSummary(
                key: key,
                runtime: runtime,
                title: title,
                cwd: "/fixture/Corral",
                cwdDisplay: "Corral",
                mtime: mtime,
                attention: attention,
                lastAgent: "Latest reply preview",
                lastMessageRole: "assistant",
                pinned: pinned,
                marker: marker
            )
        }

        let weekdayRows: [(Int, String)] = [
            (2, "Two days ago"),
            (3, "Three days ago"),
            (4, "Four days ago"),
            (5, "Five days ago"),
            (6, "Six days ago"),
        ]
        let sessions: [SessionSummary] = [
            row("claude:pinned-waiting", "Pinned waiting", mtime(daysAgo: 12),
                attention: .waiting, pinned: true, marker: "waiting"),
            row("claude:today-waiting", "Waiting today", now.timeIntervalSince1970 - 60,
                attention: .waiting, marker: "waiting"),
            row("codex:yesterday", "Yesterday session", mtime(daysAgo: 1), runtime: "codex"),
        ] + weekdayRows.map { offset, title in
            row("claude:day-\(offset)", title, mtime(daysAgo: offset))
        } + [
            row("pi:earlier", "Earlier session", mtime(daysAgo: 9), runtime: "pi"),
        ]
        store.updateSessions(sessions)
        return store
    }()
    @State private var sectionExpansion = SessionSectionExpansion()

    private func isExpanded(_ section: SessionListStore.Section) -> Bool {
        sectionExpansion.isExpanded(
            section.id,
            hasActiveScope: false,
            defaultExpanded: SessionListSectionContent.defaultExpanded(for: section)
        )
    }

    private var projection: String {
        store.sections.map { section in
            "\(section.id)|\(SessionListSectionContent.sectionTitle(for: section))|\(section.sessions.count)"
        }.joined(separator: ";")
    }

    var body: some View {
        let sections = store.sections
        NavigationStack {
            List {
                SessionListSectionContent.render(
                    sections: sections,
                    isExpanded: { isExpanded($0) },
                    row: { session in
                        SessionListItem(
                            session: session,
                            onPin: nil,
                            onStop: {},
                            onDelete: { _ in }
                        )
                        .accessibilityIdentifier("inspection.date_group.row.\(session.key)")
                    },
                    header: { section in
                        SessionListSectionHeader(
                            sectionID: section.id,
                            title: SessionListSectionContent.sectionTitle(for: section),
                            count: section.sessions.count.formatted(),
                            isSmartSection: false,
                            statusMarker: SessionPresentation.sectionHeaderStatusDot(
                                in: section.sessions,
                                surface: .inline(isExpanded: isExpanded(section))
                            ),
                            isExpanded: Binding(
                                get: { isExpanded(section) },
                                set: { next in
                                    sectionExpansion.setExpanded(next, for: section.id, hasActiveScope: false)
                                }
                            )
                        )
                    }
                )
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(.top, Space.sm, for: .scrollContent)
            .listSectionSpacing(Space.sm)
            .environment(\.defaultMinListHeaderHeight, SessionListLayout.sectionHeaderHeight)
            .accessibilityIdentifier("inspection.session_date_groups")
            .navigationTitle("dev")
            .navigationBarTitleDisplayMode(.inline)
        }
        .background(Palette.pageCanvas.ignoresSafeArea())
        .overlay(alignment: .topTrailing) {
            Text(verbatim: "projection")
                .font(.system(size: 1))
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityIdentifier("inspection.date_groups.projection")
                .accessibilityValue(projection)
        }
    }
}

/// Offline `#if DEBUG` fixture for a sole server-ordered Other section: renders
/// flat session rows without any section header or collapsible disclosure.
struct SmartOtherLayoutInspection: View {
    private let now: Double = 1_797_200_000
    private var sessions: [SessionSummary] {
        [
            SessionSummary(
                key: "codex:other-1", runtime: "codex", title: "Build expense tracker",
                cwd: "/work/expense", cwdDisplay: "expense", mtime: now - 25, live: true
            ),
            SessionSummary(
                key: "claude:other-2", runtime: "claude", title: "Tidy release notes",
                cwd: "/work/docs", cwdDisplay: "docs", mtime: now - 90, live: false
            ),
        ]
    }

    private var sections: [SessionListStore.Section] {
        let json = """
        {
          "revision": 42,
          "generated_at": \(now),
          "staging_new": [], "pinned_active": [], "groups": [], "fallback_recent": [],
          "sections": [
            {
              "id": "server-other", "name": "Other", "kind": "other", "last_active_at": \(now - 25),
              "sessions": [
                {"key": "codex:other-1", "title": "Build expense tracker", "runtime": "codex", "mtime": \(now - 25), "live": true},
                {"key": "claude:other-2", "title": "Tidy release notes", "runtime": "claude", "mtime": \(now - 90), "live": false}
              ]
            }
          ]
        }
        """
        guard let snapshot = try? JSONDecoder().decode(SmartListSnapshot.self, from: Data(json.utf8)) else {
            return []
        }
        return SessionListStore.Section.smartSections(
            snapshot: snapshot,
            sessions: sessions,
            now: now,
            allowEmbeddedFallback: true,
            isDeleted: { _ in false },
            resolveKey: { $0 }
        )
    }

    var body: some View {
        let projected = sections
        NavigationStack {
            List {
                SessionListSectionContent.render(
                    sections: projected,
                    isExpanded: { _ in true },
                    row: { session in
                        SessionListItem(
                            session: session,
                            onPin: nil,
                            onStop: {},
                            onDelete: { _ in }
                        )
                        .accessibilityIdentifier("inspection.other.row.\(session.key)")
                    },
                    header: { section in
                        SessionListSectionHeader(
                            sectionID: section.id,
                            title: String(localized: "sessions.smart.fallback"),
                            count: section.sessions.count.formatted(),
                            isSmartSection: true,
                            statusMarker: nil,
                            isExpanded: .constant(true)
                        )
                    }
                )
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(.top, Space.sm, for: .scrollContent)
            .environment(\.defaultMinListHeaderHeight, SessionListLayout.sectionHeaderHeight)
            .accessibilityIdentifier("inspection.smart_other_list")
            .navigationTitle("Other fixture")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// Offline `#if DEBUG` fixture rendering the production `ComposerBar` and
/// `ComposerModelPickerPopover` above a 336 pt simulated keyboard obstacle so
/// XCUITests verify upward popover presentation (`arrowEdge: .bottom` on iOS)
/// and height clamping even when UIKit has abundant window space below the composer.
/// Minimal debug-only stub ensuring offline composer layout fixtures always
/// exercise the trailing voice button beside send, even in open-source builds.
@MainActor
private final class InspectionVoiceInputPluginStub: VoiceInputPlugin {
    let id = "inspection.voice.stub"
    let name = "voice"
    let version = "0.0.0"
    let isAvailable = true
    var isUserEnabled = true
    let isEntitled = true
    let statusSummary = ""
    let snapshot = VoiceInputSnapshot()

    func startDictation(
        contextSummary: String?,
        onChange: @escaping @MainActor (VoiceInputSnapshot) -> Void,
        onCommit: @escaping @MainActor (String) -> Void
    ) {}

    func stopDictation() {}
    func cancelDictation() {}

    func makeSettingsSheet() -> AnyView {
        AnyView(EmptyView())
    }
}

struct ComposerPopoverLayoutInspection: View {
    @State private var draft = ""
    @State private var images: [DraftImageAttachment] = []
    @State private var files: [DraftFileAttachment] = []
    @State private var currentModel = "gemini-4-neon"
    @State private var currentEffort = "high"
    @State private var restoredVoicePlugin: (any VoiceInputPlugin)?

    private let catalog = SessionModelsResponse(
        currentModel: "gemini-4-neon",
        currentEffort: "high",
        canSwitchModel: true,
        canSwitchEffort: true,
        requiresIdle: false,
        models: [
            SessionModelOption(id: "gemini-4-neon", label: "Gemini 4 Neon", efforts: ["low", "medium", "high", "xhigh"], defaultEffort: "high"),
            SessionModelOption(id: "gemini-4-carbon", label: "Gemini 4 Carbon", efforts: ["low", "medium", "high"], defaultEffort: "medium"),
            SessionModelOption(id: "gemini-4-hydrogen", label: "Gemini 4 Hydrogen", efforts: ["low", "medium", "high"], defaultEffort: "high"),
            SessionModelOption(id: "orchestrator-neon", label: "Orchestrator (Neon)", efforts: ["medium", "high"], defaultEffort: "high"),
            SessionModelOption(id: "orchestrator-carbon", label: "Orchestrator (Carbon)", efforts: ["medium", "high"], defaultEffort: "medium"),
            SessionModelOption(id: "claude-opus-5.5", label: "Claude Opus 5.5", efforts: ["low", "medium", "high"], defaultEffort: "high"),
            SessionModelOption(id: "claude-sonnet-5.5", label: "Claude Sonnet 5.5", efforts: ["low", "medium", "high"], defaultEffort: "medium"),
            SessionModelOption(id: "gpt-6.3-astra", label: "GPT-6.3 Astra", efforts: ["low", "medium", "high", "xhigh"], defaultEffort: "high"),
            SessionModelOption(id: "deepseek-v4.1", label: "DeepSeek V4.1 Flash", efforts: ["low", "high"], defaultEffort: "high"),
            SessionModelOption(id: "qwen-4-coder", label: "Qwen 4 Coder", efforts: ["medium", "high"], defaultEffort: "medium"),
            SessionModelOption(id: "llama-5-scout", label: "Llama 5 Scout", efforts: ["medium"], defaultEffort: "medium"),
        ],
        efforts: ["low", "medium", "high", "xhigh"]
    )

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let keyboardHeight = max(220, min(336, (proxy.size.height * 0.40).rounded()))
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Space.md) {
                            Text("Fixture conversation transcript above the composer.")
                                .padding()
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 14).fill(Color.secondary.opacity(0.12)))
                        }
                        .padding()
                    }

                    ComposerBar(
                        text: $draft,
                        attachments: $images,
                        fileAttachments: $files,
                        modelParts: ComposerModelParts(model: "Gemini 4 Neon", effort: "High"),
                        modelCatalog: catalog,
                        currentModelRaw: currentModel,
                        currentEffortRaw: currentEffort,
                        onSelectModelAndEffort: { model, effort in
                            if let model { currentModel = model }
                            if let effort { currentEffort = effort }
                        },
                        onSend: { _, _, _ in }
                    )

                    // Simulates an open iOS system keyboard (~40% of screen height, up to 336 pt)
                    // so the composer sits mid-screen and UIKit would open downward if `arrowEdge`
                    // regressed back to `.top`.
                    Rectangle()
                        .fill(Color.secondary.opacity(0.14))
                        .frame(height: keyboardHeight)
                        .overlay {
                            Text("Simulated Keyboard Obstacle (\(Int(keyboardHeight)) pt)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityIdentifier("inspection.keyboard_obstacle")
                }
            }
            .background(Palette.pageCanvas.ignoresSafeArea())
            .navigationTitle("Fixture Chat")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if !VoiceInputPluginRegistry.shared.isEnabled {
                    restoredVoicePlugin = VoiceInputPluginRegistry.shared.plugin
                    VoiceInputPluginRegistry.shared.register(InspectionVoiceInputPluginStub())
                }
            }
            .onDisappear {
                if let restoredVoicePlugin {
                    VoiceInputPluginRegistry.shared.register(restoredVoicePlugin)
                    self.restoredVoicePlugin = nil
                }
            }
        }
    }
}

/// Offline `#if DEBUG` fixture rendering the production `ComposerCompletionPopup`
/// floating above `ComposerBar` and a 40%-height simulated keyboard obstacle.
struct ComposerCompletionLayoutInspection: View {
    @State private var draft = "/au"
    @State private var images: [DraftImageAttachment] = []
    @State private var files: [DraftFileAttachment] = []
    @State private var selectedTitle = ""

    private let items: [ComposerCompletionItem] = [
        .skill(ComposerSkillItem(name: "audit", description: "Audit a design or module from multiple perspectives")),
        .skill(ComposerSkillItem(name: "auto-review", description: "Review recent diff for defects and regressions")),
        .skill(ComposerSkillItem(name: "release", description: "Prepare version bumps, notes, tags and packages")),
        .skill(ComposerSkillItem(name: "diagnose", description: "Build a timeline and evidence chain for faults")),
    ]

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let keyboardHeight = max(220, min(336, (proxy.size.height * 0.40).rounded()))
                VStack(spacing: 0) {
                    Spacer(minLength: 0)

                    if selectedTitle.isEmpty {
                        ComposerCompletionPopup(
                            items: items,
                            query: "au",
                            selectedIndex: 0,
                            onSelect: { item in
                                if case .skill(let skill) = item {
                                    selectedTitle = "/skill:\(skill.name)"
                                    draft = "/skill:\(skill.name) "
                                }
                            }
                        )
                        .padding(.horizontal, Space.sm)
                        .padding(.bottom, Space.xs)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("composer.completion_popup")
                    }

                    ComposerBar(
                        text: $draft,
                        attachments: $images,
                        fileAttachments: $files,
                        onSend: { _, _, _ in }
                    )

                    Rectangle()
                        .fill(Color.secondary.opacity(0.14))
                        .frame(height: keyboardHeight)
                        .overlay {
                            Text(selectedTitle.isEmpty ? "Simulated Keyboard Obstacle" : selectedTitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityIdentifier("inspection.keyboard_obstacle")
                        .accessibilityValue(selectedTitle)
                }
            }
            .background(Palette.pageCanvas.ignoresSafeArea())
            .navigationTitle("Completion Fixture")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private final class AgentTerminalStripContainerView: UIView {
    let terminal: ShellTerminalHost
    let strip: TerminalShortcutStrip

    override init(frame: CGRect) {
        let host = ShellTerminalHost(
            frame: CGRect(x: 0, y: 0, width: 390, height: 240),
            fontSize: ShellTerminalHost.fontSize,
            isAgent: true
        )
        terminal = host
        strip = TerminalShortcutStrip(terminal: host)
        super.init(frame: frame)
        strip.translatesAutoresizingMaskIntoConstraints = false
        addSubview(strip)
        NSLayoutConstraint.activate([
            strip.leadingAnchor.constraint(equalTo: leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: trailingAnchor),
            strip.topAnchor.constraint(equalTo: topAnchor),
            strip.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

private struct TerminalShortcutStripHost: UIViewRepresentable {
    func makeUIView(context: Context) -> AgentTerminalStripContainerView {
        AgentTerminalStripContainerView()
    }

    func updateUIView(_ uiView: AgentTerminalStripContainerView, context: Context) {
        uiView.strip.refreshState()
    }
}

/// Offline `#if DEBUG` fixture hosting the real UIKit `TerminalShortcutStrip`
/// bound to an Agent TUI `ShellTerminalHost` directly above a simulated keyboard
/// obstacle to verify key fit, hittability, and absence of the voice mic key.
struct TerminalShortcutStripInspection: View {
    @State private var restoredVoicePlugin: (any VoiceInputPlugin)?

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let keyboardHeight = max(220, min(336, (proxy.size.height * 0.40).rounded()))
                VStack(spacing: 0) {
                    Color.black.opacity(0.92)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay {
                            Text("Terminal Viewport Fixture")
                                .font(.caption.monospaced())
                                .foregroundStyle(.white.opacity(0.6))
                        }

                    TerminalShortcutStripHost()
                        .frame(height: 40)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("inspection.terminal_strip")

                    Rectangle()
                        .fill(Color.secondary.opacity(0.14))
                        .frame(height: keyboardHeight)
                        .accessibilityElement(children: .ignore)
                        .accessibilityIdentifier("inspection.keyboard_obstacle")
                }
            }
            .navigationTitle("Terminal Fixture")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if !VoiceInputPluginRegistry.shared.isEnabled {
                    restoredVoicePlugin = VoiceInputPluginRegistry.shared.plugin
                    VoiceInputPluginRegistry.shared.register(InspectionVoiceInputPluginStub())
                }
            }
            .onDisappear {
                if let restoredVoicePlugin {
                    VoiceInputPluginRegistry.shared.register(restoredVoicePlugin)
                    self.restoredVoicePlugin = nil
                }
            }
        }
    }
}

/// Offline `#if DEBUG` fixture rendering the real `SessionTextSizeSettingsView`.
struct SettingsTextSizeLayoutInspection: View {
    var body: some View {
        NavigationStack {
            SessionTextSizeSettingsView()
        }
    }
}

/// Offline `#if DEBUG` fixture hosting the real `ChatView` with a completed
/// folded turn (`Worked for 1m 23s`), a short assistant reply, and an
/// overflowing Markdown assistant reply (>50% screen height) that exposes the
/// top-right full-screen expand button.
struct ChatTurnAndExpandInspection: View {
    @State private var store: ConversationStore = {
        let base: Double = 1_765_000_000
        let s = ConversationStore(
            sessionKey: "fixture-turn-expand",
            client: nil,
            live: false,
            attention: .none,
            hostID: ""
        )
        let longMarkdown = """
        ## Architecture Summary

        Below is the complete walkthrough of the changes applied across the shared conversation timeline and the iOS full-screen reader:

        - Replaced the left-aligned `Worked for` disclosure row with a **centered editorial hairline divider** that pairs naturally with the surrounding Pine Slate typography and message rhythm.
        - Matched both `TurnFoldToggleView` and `TurnFoldCollapseButtonView` to the same rule weight, label scale, and trailing chevron so expanding and collapsing feel symmetric.
        - Added `onOverflowChange` reporting inside `SelectableAttributedText.sizeThatFits` so the bubble knows immediately when its content exceeds the 50% screen height cap without mutating layout mid-pass.
        - Mounted the full-screen reader cover at `ChatView` level (never inside a `LazyVStack` row) and handed off file-link and diagram inspections inside `onDismiss`.

        ```swift
        struct ExpandActionMetrics {
            static let visualCircle: CGFloat = 28
            static let hitTarget: CGFloat = 40
            static let cornerInset: CGFloat = 2
        }
        ```

        ### Verification Checklist

        1. Confirm the collapsed `Worked for 1m 23s` divider sits centered horizontally with crisp physical hairlines in both light and dark modes.
        2. Expand the turn and confirm intermediate assistant prose and tool capsules appear inline with a matching centered `Collapse` divider above the final reply.
        3. Verify the short 2-line assistant reply stays clean with no expand icon button in its top-right corner.
        4. Open the long assistant reply in full screen, verify Copy Markdown and native Close controls work smoothly, and scroll down to confirm the final paragraph is fully readable.

        **End of full message — every line below the fold is now visible without inner-bubble scrolling.**
        """
        s.messages = [
            RichMessage(
                seq: 1,
                role: "user",
                text: "Polish the Worked for divider and add full-screen expand for long replies.",
                timestamp: base,
                turnID: 1
            ),
            RichMessage(
                seq: 2,
                role: "assistant",
                text: "Inspecting TurnFoldToggleView and MessageBubbleView layout metrics.",
                timestamp: base + 12,
                turnID: 1,
                phase: "commentary"
            ),
            RichMessage(
                seq: 3,
                role: "assistant",
                text: nil,
                timestamp: base + 40,
                tools: [
                    ToolCall(
                        callID: "t1",
                        name: "read_file",
                        kind: "read",
                        summary: "Read Shared/UI/Chat/TurnFoldToggleView.swift",
                        status: "ok"
                    )
                ],
                turnID: 1,
                phase: "commentary"
            ),
            RichMessage(
                seq: 4,
                role: "assistant",
                text: "Short summary: updated the divider spacing and verified light/dark contrast.",
                timestamp: base + 83,
                turnID: 1,
                phase: "final",
                turnDurationSeconds: 83
            ),
            RichMessage(
                seq: 5,
                role: "user",
                text: "Can you also write up the full architecture details and checklist?",
                timestamp: base + 120,
                turnID: 2
            ),
            RichMessage(
                seq: 6,
                role: "assistant",
                text: longMarkdown,
                timestamp: base + 148,
                turnID: 2,
                phase: "final",
                turnDurationSeconds: 28
            ),
        ]
        return s
    }()

    var body: some View {
        NavigationStack {
            ChatView(
                store: store,
                runtimeID: "codex",
                sessionTitle: "Chat Polish",
                sessionMarker: nil,
                isConnected: true,
                isSending: false,
                showAgentActivity: true,
                autoCollapseCompletedTurns: true
            )
            .navigationTitle("Chat Polish")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// Offline `#if DEBUG` fixture hosting the real `CocoChatScreen` inside a
/// `NavigationStack` with seeded conversation messages so layout contract tests
/// verify no legacy `"Earlier in Coco"` strip or false `"No messages yet"` empty
/// state reappears, and that transcript content stays cleanly below the bar.
struct CocoChatLayoutInspection: View {
    @Environment(AppModel.self) private var appModel
    @State private var agent = CocoAgentSessionStore.shared
    @State private var jobsStore = CocoJobsStore.shared
    @State private var navBarRect: CGRect = .zero
    @State private var chatRect: CGRect = .zero
    @State private var composerRect: CGRect = .zero
    @State private var didSeed = false

    private let fixtureHost = HostInfo(
        hostID: "fixture-coco-host",
        name: "Fixture Mac",
        publicKeyHex: String(repeating: "0", count: 64)
    )

    private var geometryJSON: String {
        func box(_ rect: CGRect) -> [String: Double] {
            [
                "x": Double(rect.minX),
                "y": Double(rect.minY),
                "width": Double(rect.width),
                "height": Double(rect.height),
            ]
        }
        let payload: [String: Any] = [
            "sections": [
                "coco": [
                    "navBar": box(navBarRect),
                    "chat": box(chatRect),
                    "composer": box(composerRect),
                ]
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    var body: some View {
        NavigationStack {
            CocoChatScreen(
                agent: agent,
                hostIDOverride: fixtureHost.hostID,
                jobsStore: jobsStore
            )
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear {
                            let f = proxy.frame(in: .global)
                            chatRect = f
                            navBarRect = CGRect(x: 0, y: 0, width: f.width, height: f.minY)
                        }
                        .onChange(of: proxy.frame(in: .global)) { _, f in
                            chatRect = f
                            navBarRect = CGRect(x: 0, y: 0, width: f.width, height: f.minY)
                        }
                }
            }
            .navigationTitle("personal.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if #available(iOS 26.0, *) {
                        Button(role: .close, action: {})
                            .tint(.primary)
                            .accessibilityLabel(Text("personal.close"))
                    } else {
                        Button(action: {}) {
                            Image(systemName: "xmark")
                        }
                        .tint(.primary)
                        .accessibilityLabel(Text("personal.close"))
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(action: {}) {
                        Image(systemName: "brain.head.profile")
                    }
                    .tint(.primary)
                    .accessibilityLabel(Text("coco.memory.title"))
                }
            }
        }
        .overlay(alignment: .topLeading) {
            Text("probe")
                .font(.system(size: 1))
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityIdentifier("inspection.geometry_json")
                .accessibilityValue(geometryJSON)
        }
        .onAppear {
            guard !didSeed else { return }
            didSeed = true
            appModel.setHostsForInspection([fixtureHost])
            let base: Double = 1_798_015_740
            let store = ConversationStore(
                sessionKey: "coco:main",
                client: nil,
                live: false,
                attention: .none,
                hostID: fixtureHost.hostID
            )
            store.messages = [
                RichMessage(
                    seq: 1,
                    role: "user",
                    text: "Why didn't you send the reminder yet?",
                    timestamp: base
                ),
                RichMessage(
                    seq: 2,
                    role: "assistant",
                    text: "Sorry, the 16:49 reminder fired without completing the follow-up dispatch. I am checking quota availability and sending the message to both sessions now.",
                    timestamp: base + 3
                ),
            ]
            agent.seedForInspection(hostID: fixtureHost.hostID, store: store)
        }
    }
}

/// Offline `#if DEBUG` fixture rendering production `NewSessionSheet` with
/// realistic built-in + custom runtimes, recent projects, and Quick Start combos.
struct NewSessionLayoutInspection: View {
    private let fixtureHost = HostInfo(
        hostID: "fixture-new-session-host",
        name: "MacBook Pro",
        publicKeyHex: String(repeating: "0", count: 64)
    )

    private var seed: NewSessionSheet.InspectionSeed {
        let now = Date(timeIntervalSince1970: 1_798_015_740)
        return NewSessionSheet.InspectionSeed(
            runtimes: [
                RuntimeEntry(id: "claude", name: "Claude", available: true),
                RuntimeEntry(id: "codex", name: "Codex", available: true),
                RuntimeEntry(id: "opencode", name: "OpenCode", available: true),
                RuntimeEntry(id: "cursor", name: "Cursor", available: true),
                RuntimeEntry(id: "pi", name: "Pi", available: true),
                RuntimeEntry(id: "antigravity", name: "Antigravity", available: true),
                RuntimeEntry(
                    id: "ds",
                    name: "DeepSeek Flash",
                    available: true,
                    baseRuntime: "pi",
                    model: "deepseek-v4.1-flash",
                    effort: "max",
                    custom: true
                ),
            ],
            projects: [
                ProjectEntry(path: "/Projects/Corral", name: "Corral"),
                ProjectEntry(path: "/Projects/SeshKit", name: "SeshKit"),
                ProjectEntry(path: "/Projects/NeatWebApp", name: "NeatWebApp"),
                ProjectEntry(path: "/Projects/Subswap", name: "Subswap"),
                ProjectEntry(path: "/Projects/VoxLab", name: "VoxLab"),
                ProjectEntry(path: "/Projects/SharedPlatform", name: "SharedPlatform"),
            ],
            selectedRuntime: "claude",
            selectedProject: "/Projects/Corral",
            recentCombos: [
                RecentSessionCombo(
                    runtimeID: "claude",
                    runtimeName: "Claude",
                    projectPath: "/Projects/Corral",
                    projectName: "Corral",
                    usedAt: now
                ),
                RecentSessionCombo(
                    runtimeID: "codex",
                    runtimeName: "Codex",
                    projectPath: "/Projects/SeshKit",
                    projectName: "SeshKit",
                    usedAt: now.addingTimeInterval(-300)
                ),
                RecentSessionCombo(
                    runtimeID: "antigravity",
                    runtimeName: "Antigravity",
                    projectPath: "/Projects/NeatWebApp",
                    projectName: "NeatWebApp",
                    usedAt: now.addingTimeInterval(-900)
                ),
                RecentSessionCombo(
                    runtimeID: "pi",
                    runtimeName: "Pi",
                    projectPath: "/Projects/VoxLab",
                    projectName: "VoxLab",
                    usedAt: now.addingTimeInterval(-1800)
                ),
            ]
        )
    }

    var body: some View {
        NewSessionSheet(host: fixtureHost, inspectionSeed: seed) { _ in }
    }
}

/// Offline `#if DEBUG` fixture mounting the production `SessionListView` inside
/// a real `NavigationSplitView` so XCUITests exercise actual row taps on both
/// compact iPhone (push to detail) and regular iPad (select + already-selected
/// re-tap read acknowledgement).
struct SessionListTapInspection: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var feed: HostSessionFeed
    @State private var terminals = MobileTerminalSessions()
    @State private var selection: SessionRoute?
    @State private var preferredCompactColumn: NavigationSplitViewColumn = .sidebar
    @State private var openCount = 0
    @State private var acknowledgeCount = 0
    @State private var lastAcknowledgedKey = ""

    private let fixtureHost = HostInfo(
        hostID: "fixture-tap-host",
        name: "MacBook Pro",
        publicKeyHex: String(repeating: "0", count: 64)
    )

    init() {
        let host = HostInfo(
            hostID: "fixture-tap-host",
            name: "MacBook Pro",
            publicKeyHex: String(repeating: "0", count: 64)
        )
        let now = Date().timeIntervalSince1970
        let feed = HostSessionFeed(host: host)
        feed.listStore.updateSessions([
            SessionSummary(
                key: "claude:tap-alpha",
                runtime: "claude",
                title: "Tap Alpha Session",
                cwd: "/fixture/Corral",
                cwdDisplay: "Corral",
                mtime: now - 30,
                attention: .unread,
                lastAgent: "First session preview",
                lastMessageRole: "assistant",
                marker: "unread"
            ),
            SessionSummary(
                key: "codex:tap-beta",
                runtime: "codex",
                title: "Tap Beta Session",
                cwd: "/fixture/Corral",
                cwdDisplay: "Corral",
                mtime: now - 90,
                attention: .unread,
                lastAgent: "Second session preview",
                lastMessageRole: "assistant",
                marker: "unread"
            ),
        ])
        _feed = State(initialValue: feed)
    }

    private var isCollapsed: Bool { horizontalSizeClass != .regular }

    var body: some View {
        NavigationSplitView(preferredCompactColumn: $preferredCompactColumn) {
            SessionListView(
                host: fixtureHost,
                feed: feed,
                split: SessionSplitContext(
                    selection: Binding(
                        get: { selection },
                        set: { next in
                            selection = next
                            if let key = next?.key {
                                openCount += 1
                                feed.listStore.markReadLocally(key: key)
                            }
                        }
                    ),
                    open: { route, _ in
                        selection = route
                        openCount += 1
                        feed.listStore.markReadLocally(key: route.key)
                        preferredCompactColumn = .detail
                    },
                    acknowledgeRead: { key in
                        acknowledgeCount += 1
                        lastAcknowledgedKey = key
                        feed.listStore.markReadLocally(key: key)
                    },
                    showSettings: {},
                    showPairing: {},
                    showQuotas: {},
                    newSessionRequest: 0,
                    isCollapsed: isCollapsed
                ),
                skipsBootstrap: true
            )
        } detail: {
            VStack(spacing: 12) {
                Text(isCollapsed ? "compact" : "regular")
                    .accessibilityIdentifier("inspection.tap.layout_mode")
                Text(selection?.key ?? "none")
                    .accessibilityIdentifier("inspection.tap.selected_key")
                Text("opens=\(openCount),acks=\(acknowledgeCount),lastAck=\(lastAcknowledgedKey)")
                    .accessibilityIdentifier("inspection.tap.metrics")
                if !isCollapsed, let key = selection?.key {
                    Button("Mark Selected Unread") {
                        if let existing = feed.listStore.session(for: key) {
                            let updated = SessionSummary(
                                key: existing.key,
                                runtime: existing.runtime,
                                title: existing.title,
                                cwd: existing.cwd,
                                cwdDisplay: existing.cwdDisplay,
                                mtime: existing.mtime + 60,
                                attention: .unread,
                                lastAgent: existing.lastAgent,
                                lastMessageRole: existing.lastMessageRole,
                                marker: "unread"
                            )
                            feed.listStore.patchSession(updated)
                        }
                    }
                    .accessibilityIdentifier("inspection.tap.mark_unread")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(selection?.key ?? "Detail")
        }
        .navigationSplitViewStyle(.balanced)
        .environment(terminals)
    }
}
#endif

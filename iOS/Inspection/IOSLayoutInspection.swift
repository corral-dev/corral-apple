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
#endif

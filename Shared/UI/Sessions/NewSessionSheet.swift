import SwiftUI
#if os(macOS)
import AppKit
#endif

struct NewSessionSheet: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    let host: HostInfo
    /// Project to preselect when the host lists it (Mac: the focused pane's).
    var preferredProject = ""
    #if DEBUG
    struct InspectionSeed {
        let runtimes: [RuntimeEntry]
        let projects: [ProjectEntry]
        let selectedRuntime: String
        let selectedProject: String
        let recentCombos: [RecentSessionCombo]
    }
    var inspectionSeed: InspectionSeed? = nil
    #endif
    var onCreated: (SessionSummary) -> Void

    @State private var options = NewSessionOptions()
    @State private var recentCombos: [RecentSessionCombo] = []
    @State private var customRuntimeStore = HostCustomRuntimeStore()
    @State private var showAddCustomRuntime = false
    @State private var isCreating = false
    @State private var creatingComboID: String?
    #if os(macOS)
    @State private var showProjects = false
    @State private var customProject: ProjectEntry?
    @State private var localCorral: URL?
    @State private var isChoosingFolder = false
    @State private var fittedProjectCount: Int?
    #endif
    @State private var unconfirmedCreation: PendingSessionCreation?
    @State private var errorMessage: String?
    @State private var hapticScope = HapticScope()
    @State private var navigationPath: [NewSessionRoute] = []
    #if DEBUG
    private static var inspectedCreation = false
    #endif

    var body: some View {
        Group {
            #if os(macOS)
            macContent
            #else
            mobileContent
            #endif
        }
        .hapticScope(hapticScope)
        .task { await loadOptions() }
        .onAppear { loadRecentCombos() }
        .sheet(isPresented: $showAddCustomRuntime) {
            #if os(macOS)
            customRuntimeEditorSheet
                .modifier(MacZoomContent())
            #else
            customRuntimeEditorSheet
            #endif
        }
    }

    #if os(iOS)
    private var mobileContent: some View {
        NavigationStack(path: $navigationPath) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.lg) {
                    mobileChoosers
                    if options.isLoading {
                        HStack(spacing: Space.sm) {
                            ProgressView().controlSize(.small)
                            Text("session.new.loading")
                                .font(.subheadline)
                                .foregroundStyle(Palette.inkSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Space.md)
                        .background(
                            Palette.elevatedCanvas,
                            in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
                        )
                    }
                    if let errorMessage = errorMessage ?? options.errorMessage {
                        VStack(alignment: .leading, spacing: Space.sm) {
                            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(Palette.danger)
                            creationRecovery
                            if options.errorMessage != nil {
                                Button("action.retry") { Task { await loadOptions() } }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(options.isLoading || isCreating)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Space.md)
                        .background(
                            Palette.danger.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                        )
                    }
                    if !visibleRecentCombos.isEmpty {
                        mobileSection("session.new.quick") {
                            NewSessionChoiceFlow {
                                ForEach(visibleRecentCombos.prefix(5)) { mobileQuickStart($0) }
                            }
                        }
                    }
                }
                .padding(.horizontal, Space.base)
                .padding(.vertical, Space.md)
                .frame(maxWidth: 600, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Palette.pageCanvas)
            .navigationTitle("session.new.title")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: NewSessionRoute.self) { _ in
                NewSessionProjectList(projects: options.projects, selection: $options.selectedProject)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if #available(iOS 26.0, *) {
                        Button(role: .close) { dismiss() }
                            .tint(.primary)
                            .accessibilityIdentifier("new_session.close")
                    } else {
                        Button("action.cancel") { dismiss() }
                            .tint(.primary)
                            .accessibilityIdentifier("new_session.close")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await create() }
                    } label: {
                        ZStack {
                            Text("session.new.start")
                                .fontWeight(.semibold)
                                .opacity(isCreating ? 0 : 1)
                            if isCreating { ProgressView().controlSize(.small) }
                        }
                    }
                    .accessibilityLabel(Text("session.new.start"))
                    .accessibilityIdentifier("new_session.start")
                    .tint(Palette.accent)
                    .disabled(!canStart || isCreating)
                }
            }
        }
    }

    private func mobileSection<Content: View>(
        _ titleKey: LocalizedStringKey,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            mobileFieldLabel(titleKey)
                .padding(.horizontal, 4)
            VStack(alignment: .leading, spacing: Space.sm) {
                content()
            }
            .padding(.horizontal, Space.md)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Palette.elevatedCanvas,
                in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
            )
        }
    }
    #endif

    private var usableRuntimes: [RuntimeEntry] { options.runtimes }

    private var selectedRuntimeEntry: RuntimeEntry? {
        usableRuntimes.first { $0.id == options.selectedRuntime }
    }

    private var builtinBaseRuntimes: [RuntimeEntry] {
        options.runtimes.filter { !$0.isCustom && $0.isInstalled }
    }

    private var canAddCustomRuntime: Bool {
        appModel.client?.hostCapabilities.customRuntimes == true
            && !SessionActionsMenu.isReadonly(access: appModel.connectedAccess)
            && !builtinBaseRuntimes.isEmpty
    }

    private var customRuntimeEditorSheet: some View {
        CustomRuntimeEditorSheet(
            existing: nil,
            baseRuntimes: builtinBaseRuntimes,
            existingIDs: Set(options.runtimes.filter(\.isCustom).map(\.id)),
            loadModels: { base in
                await customRuntimeStore.loadModels(for: base)
            },
            onSave: { item in
                let client = appModel.connectedHostID == host.hostID ? appModel.client : nil
                customRuntimeStore.attach(client: client, hostID: host.hostID, access: appModel.connectedAccess)
                if let err = await customRuntimeStore.save(item) {
                    return err
                }
                if let client, appModel.connectedHostID == host.hostID {
                    await options.reloadRuntimes(selecting: item.id) { method in
                        try await client.call(method)
                    }
                }
                return nil
            }
        )
    }

    private func openCustomRuntimeEditor() {
        let client = appModel.connectedHostID == host.hostID ? appModel.client : nil
        customRuntimeStore.attach(client: client, hostID: host.hostID, access: appModel.connectedAccess)
        showAddCustomRuntime = true
    }

    private var visibleRecentCombos: [RecentSessionCombo] {
        let installed = Set(usableRuntimes.map { $0.id.lowercased() })
        return recentCombos.filter { installed.contains($0.runtimeID.lowercased()) }
    }

    private var canStart: Bool {
        #if os(macOS)
        if isChoosingFolder { return false }
        if let customProject, options.selectedProject == customProject.path {
            return options.isReady && !options.isLoading
                && usableRuntimes.contains { $0.id == options.selectedRuntime }
        }
        #endif
        return options.canCreate
    }

    #if os(macOS)
    private static let macDialogWidth: CGFloat = 560
    private static let macProjectChipMaxLabelWidth: CGFloat = 156
    private static let macProjectMaxRows = 2

    /// Manual assistant/project choices and primary actions first, followed by
    /// a secondary bottom tray for remembered one-click combinations.
    private var macContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("session.new.title")
                .interfaceFont(.title2.weight(.semibold))
                .interfacePadding(.horizontal, Space.xl)
                .interfacePadding(.top, Space.xl)
                .interfacePadding(.bottom, Space.lg)

            VStack(alignment: .leading, spacing: Space.sm * interfaceScale) {
                macFieldLabel("session.new.runtime")
                if options.isReady && !options.isLoading && usableRuntimes.isEmpty {
                    HStack(alignment: .center, spacing: Space.md * interfaceScale) {
                        VStack(alignment: .leading, spacing: 3 * interfaceScale) {
                            Label("session.new.no_assistants", systemImage: "exclamationmark.circle")
                                .interfaceFont(.callout.weight(.medium))
                            Text("session.new.no_assistants.hint")
                                .interfaceFont(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: Space.sm * interfaceScale)
                        Button("mac.pairing.check_again") {
                            Task { await loadOptions() }
                        }
                        .buttonStyle(.bordered)
                    }
                    .interfacePadding(.bottom, Space.md)
                } else {
                    MacFilterChoices {
                        ForEach(usableRuntimes) { runtime in
                            MacQuickFilterButton(selected: runtime.id == options.selectedRuntime) {
                                if let logo = Palette.runtimeLogoName(runtime.effectiveBaseRuntimeID) {
                                    Image(logo)
                                        .resizable()
                                        .renderingMode(.original)
                                        .scaledToFit()
                                        .interfaceFrame(width: 16, height: 16)
                                        .accessibilityHidden(true)
                                }
                                Text(verbatim: runtime.displayName)
                            } action: {
                                options.selectedRuntime = runtime.id
                            }
                            .help(Text(verbatim: runtime.modelSummary ?? runtime.displayName))
                        }
                        if canAddCustomRuntime {
                            MacQuickFilterButton(selected: false) {
                                Image(systemName: "plus")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                                Text("session.new.runtime.custom")
                                    .foregroundStyle(.secondary)
                            } action: {
                                openCustomRuntimeEditor()
                            }
                            .accessibilityIdentifier("corral.newSession.addCustomRuntime")
                        }
                    }
                    .interfacePadding(.bottom, selectedRuntimeEntry?.isCustom == true ? Space.xs : Space.md)
                    if let summary = selectedRuntimeEntry?.modelSummary,
                       selectedRuntimeEntry?.isCustom == true {
                        Text(verbatim: summary)
                            .interfaceFont(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .interfacePadding(.bottom, Space.md)
                    }
                }
                macFieldLabel("session.new.project")
                projectChoices
                    .overlay(alignment: .leading) {
                        if options.isLoading && options.projects.isEmpty { ProgressView().interfaceControlSize(.small) }
                    }
                creationRecovery
                if let message = errorMessage ?? options.errorMessage {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: message)
                            .interfaceFont(.callout)
                            .foregroundStyle(Palette.danger)
                            .fixedSize(horizontal: false, vertical: true)
                        if options.errorMessage != nil {
                            Button("action.retry") { Task { await loadOptions() } }
                                .disabled(options.isLoading || isCreating)
                        }
                    }
                }
            }
            .disabled(options.isLoading || isCreating || isChoosingFolder)
            .interfacePadding(.horizontal, Space.xl)
            .interfacePadding(.bottom, Space.md)

            macFooter

            if !visibleRecentCombos.isEmpty {
                Divider()
                macQuickStartTray
            }
        }
        .interfaceFrame(width: Self.macDialogWidth)
        .focusEffectDisabled()
        .task {
            guard !MacHostCommand.isSandboxed,
                  let corral = await MacHostCommand.locateCorral(),
                  await MacHostCommand.localHostID(corral: corral) == host.hostID,
                  !Task.isCancelled else { return }
            localCorral = corral
        }
    }

    /// Remembered starts for installed runtimes sit below Cancel / Start.
    private var macQuickStartTray: some View {
        VStack(alignment: .leading, spacing: Space.sm * interfaceScale) {
            Text("session.new.quick")
                .interfaceFont(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            MacFilterChoices {
                ForEach(visibleRecentCombos) { quickStartButton($0) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .interfacePadding(.horizontal, Space.xl)
        .interfacePadding(.top, Space.md)
        .interfacePadding(.bottom, Space.lg)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035))
    }

    /// Kept separate from the rest of the dialog: one long modifier chain in
    /// this position made the accessibility overloads ambiguous (Xcode 27.2).
    private var selectedProjectIsInQuickRow: Bool {
        quickProjects.contains { $0.path == options.selectedProject }
    }

    @ViewBuilder
    private var projectChoices: some View {
        if options.isReady && !options.isLoading && macProjects.isEmpty, let open = popoverOpenFolder {
            Button(action: open) {
                Label("session.new.project.choose_folder", systemImage: "folder")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("corral.newSession.openFolder")
        } else {
            MacNewSessionProjectFlow(
                horizontalSpacing: 6 * interfaceScale,
                verticalSpacing: Space.sm * interfaceScale
            ) {
                ForEach(quickProjects) { project in
                    macProjectButton(project)
                        .help(Text(verbatim: project.path))
                }
                // Highlight the trailing picker only when the chosen project is
                // outside the visible quick set; otherwise show a neutral More button.
                MacQuickFilterButton(selected: selectedProject != nil && !selectedProjectIsInQuickRow) {
                    projectSummaryLabel
                } action: {
                    showProjects = true
                }
                .accessibilityLabel(Text("session.new.project"))
                .accessibilityValue(projectSummaryLabel.title)
                .accessibilityIdentifier("corral.newSession.project")
                .help(selectedProject.map { Text(verbatim: $0.path) } ?? projectSummaryLabel.title)
                .popover(isPresented: $showProjects) {
                    MacNewSessionProjectPopover(
                        onOpenFolder: popoverOpenFolder,
                        projects: macProjects, selection: $options.selectedProject
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                MacNewSessionProjectFitLayout(
                    maxRows: Self.macProjectMaxRows,
                    horizontalSpacing: 6 * interfaceScale
                ) {
                    ForEach(projectCandidates) { project in
                        macProjectButton(project)
                    }
                    MacQuickFilterButton(selected: selectedProject != nil && !selectedProjectIsInQuickRow) {
                        projectSummaryLabel
                    } action: {}
                    Color.clear
                        .onGeometryChange(for: Int.self) { Int($0.size.width.rounded()) } action: { count in
                            if fittedProjectCount != count { fittedProjectCount = count }
                        }
                }
                .hidden()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }

    private func macProjectButton(_ project: ProjectEntry) -> some View {
        MacQuickFilterButton(selected: project.path == options.selectedProject) {
            Text(verbatim: project.displayName)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: Self.macProjectChipMaxLabelWidth * interfaceScale)
        } action: {
            options.selectedProject = project.path
        }
    }

    private var popoverOpenFolder: (() -> Void)? {
        guard localCorral != nil else { return nil }
        return openFolder
    }

    private var macProjects: [ProjectEntry] {
        ProjectEntry.catalog(options.projects, including: customProject)
    }

    private func openFolder() {
        guard let corral = localCorral, !isChoosingFolder, !isCreating else { return }
        showProjects = false
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = String(localized: "session.new.project.open_folder")
        if !options.selectedProject.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: options.selectedProject, isDirectory: true)
        }
        isChoosingFolder = true
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let folder = panel.url else {
                isChoosingFolder = false
                return
            }
            Task { @MainActor in
                defer { isChoosingFolder = false }
                do {
                    let path = try await MacHostCommand.allowProject(folder, hostID: host.hostID, corral: corral)
                    guard !Task.isCancelled, appModel.connectedHostID == host.hostID else { return }
                    customProject = ProjectEntry(path: path, name: nil)
                    options.selectedProject = path
                    errorMessage = nil
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    /// An action, not a choice: it never shows a selected state, and a click
    /// creates the remembered combination at once.
    private func quickStartButton(_ combo: RecentSessionCombo) -> some View {
        let runtime = combo.runtimeName ?? options.runtimes.first { $0.id == combo.runtimeID }?.name ?? combo.runtimeID
        return MacQuickFilterButton(selected: false) {
            if creatingComboID == combo.id {
                ProgressView()
                    .controlSize(.mini)
                    .interfaceFrame(width: 16, height: 16)
            } else if let logo = Palette.runtimeLogoName(combo.baseRuntimeID ?? combo.runtimeID) {
                Image(logo)
                    .resizable()
                    .renderingMode(.original)
                    .scaledToFit()
                    .interfaceFrame(width: 16, height: 16)
                    .accessibilityHidden(true)
            }
            Text(verbatim: combo.projectLabel)
        } action: {
            Task { await createFromCombo(combo) }
        }
        .disabled(isCreating)
        .help(String(localized: "session.new.start_in \(runtime) \(combo.projectLabel)")
            + (combo.projectPath.isEmpty ? "" : "\n" + (combo.projectPath as NSString).abbreviatingWithTildeInPath))
        .accessibilityLabel(Text(combo.title))
        .accessibilityHint(Text("session.new.recent.hint"))
        .contextMenu {
            Button("session.new.quick.remove", role: .destructive) { deleteCombo(combo) }
        }
    }

    private func macFieldLabel(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .interfaceFont(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    private var projectCandidates: [ProjectEntry] {
        Array(options.projects.filter { !$0.path.isEmpty }.prefix(24))
    }

    /// Selection never reorders or expands the recent quick set; pack up to two
    /// wrapped rows using exact measured button widths so row two stays full.
    private var quickProjects: [ProjectEntry] {
        let candidates = projectCandidates
        guard let fittedProjectCount else {
            return Array(candidates.prefix(10))
        }
        return Array(candidates.prefix(min(fittedProjectCount, candidates.count)))
    }

    private var selectedProject: ProjectEntry? {
        macProjects.first { $0.path == options.selectedProject }
    }

    private var projectSummaryLabel: ProjectFilterSummaryLabel {
        let project = selectedProjectIsInQuickRow ? nil : selectedProject
        return ProjectFilterSummaryLabel(
            selected: project.map { [$0.path.isEmpty ? .noProject : .project(path: $0.path)] } ?? [],
            options: project.map { [SessionProjectOption(path: $0.path, label: $0.displayName)] } ?? [],
            maximumNameWidth: 92 * interfaceScale
        )
    }

    private var macFooter: some View {
        HStack(spacing: Space.md * interfaceScale) {
            if let project = selectedProject, !project.path.isEmpty {
                Text(verbatim: (project.path as NSString).abbreviatingWithTildeInPath)
                    .interfaceFont(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(project.path)
            }
            Spacer(minLength: Space.md * interfaceScale)
            if isCreating { ProgressView().interfaceControlSize(.small) }
            Button("action.cancel") { dismiss() }
                .tint(.primary)
                .keyboardShortcut(.cancelAction)
            Button("session.new.start") { Task { await create() } }
                .buttonStyle(.borderedProminent)
                .tint(Palette.accent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canStart || isCreating)
        }
        .interfaceControlSize(.large)
        .interfacePadding(.horizontal, Space.xl)
        .interfacePadding(.vertical, Space.base)
    }
    #else
    /// Grouped native cards holding compact content-sized capsule flows.
    /// Assistant and Project always lead; Quick Start sits in its own compact card below.
    private var mobileChoosers: some View {
        VStack(alignment: .leading, spacing: Space.lg) {
            mobileSection("session.new.runtime") {
                if options.isReady && !options.isLoading && usableRuntimes.isEmpty {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Label("session.new.no_assistants", systemImage: "exclamationmark.circle")
                            .font(.callout.weight(.medium))
                        Text("session.new.no_assistants.hint")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("mac.pairing.check_again") {
                            Task { await loadOptions() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                } else {
                    NewSessionChoiceFlow {
                        ForEach(usableRuntimes) { runtime in
                            NewSessionChoiceButton(selected: runtime.id == options.selectedRuntime) {
                                mobileRuntimeLogo(runtime.effectiveBaseRuntimeID)
                                Text(verbatim: runtime.displayName)
                            } action: {
                                options.selectedRuntime = runtime.id
                                HapticFeedback.shared.emit(.selection)
                            }
                        }
                        if canAddCustomRuntime {
                            NewSessionChoiceButton(selected: false) {
                                Image(systemName: "plus")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Palette.inkSecondary)
                                    .accessibilityHidden(true)
                                Text("session.new.runtime.custom")
                                    .foregroundStyle(Palette.inkSecondary)
                            } action: {
                                openCustomRuntimeEditor()
                            }
                            .accessibilityIdentifier("corral.newSession.addCustomRuntime")
                        }
                    }
                    if let summary = selectedRuntimeEntry?.modelSummary,
                       selectedRuntimeEntry?.isCustom == true {
                        Divider().opacity(0.45)
                        Text(verbatim: summary)
                            .font(.caption.monospaced())
                            .foregroundStyle(Palette.inkSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.top, 2)
                    }
                }
            }

            mobileSection("session.new.project") {
                NewSessionChoiceFlow {
                    ForEach(mobileQuickProjects) { project in
                        NewSessionChoiceButton(selected: project.path == options.selectedProject) {
                            Text(verbatim: project.displayName)
                        } action: {
                            options.selectedProject = project.path
                            HapticFeedback.shared.emit(.selection)
                        }
                    }
                    NewSessionChoiceButton {
                        Text("sessions.filter.more")
                            .foregroundStyle(Palette.inkSecondary)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Palette.inkTertiary)
                            .accessibilityHidden(true)
                    } action: {
                        navigationPath.append(.projects)
                    }
                    .disabled(options.projects.isEmpty)
                }
                if !options.selectedProject.isEmpty {
                    Divider().opacity(0.45)
                    HStack(spacing: Space.xs) {
                        Image(systemName: "folder")
                            .font(.caption2)
                            .foregroundStyle(Palette.inkTertiary)
                        Text(verbatim: (options.selectedProject as NSString).abbreviatingWithTildeInPath)
                            .font(Typography.sessionPath)
                            .foregroundStyle(Palette.inkSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .disabled(options.isLoading || isCreating)
    }

    private var mobileQuickProjects: [ProjectEntry] {
        let limit = 6
        var projects = Array(options.projects.filter { !$0.path.isEmpty }.prefix(limit))
        if !projects.contains(where: { $0.path == options.selectedProject }),
           let selected = options.projects.first(where: { $0.path == options.selectedProject }) {
            if projects.count == limit { projects.removeLast() }
            projects.append(selected)
        }
        return projects
    }

    private func mobileFieldLabel(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(.footnote.weight(.medium))
            .foregroundStyle(Palette.inkSecondary)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func mobileRuntimeLogo(_ runtimeID: String) -> some View {
        if let logo = Palette.runtimeLogoName(runtimeID) {
            Image(logo)
                .resizable()
                .renderingMode(.original)
                .scaledToFit()
                .frame(width: 17, height: 17)
                .accessibilityHidden(true)
        }
    }
    #endif

    #if os(iOS)
    /// Compact content-width one-tap launch pill (owner decision 2026-10-22).
    /// Trailing subtle arrow distinguishes instant launch from selection chips above.
    private func mobileQuickStart(_ combo: RecentSessionCombo) -> some View {
        NewSessionChoiceButton(isAction: true) {
            if creatingComboID == combo.id {
                ProgressView().controlSize(.mini)
                    .frame(width: 17, height: 17)
            } else {
                mobileRuntimeLogo(combo.baseRuntimeID ?? combo.runtimeID)
            }
            VStack(alignment: .leading, spacing: 1 * interfaceScale) {
                Text(verbatim: combo.projectLabel)
                if needsPath(combo) {
                    Text(verbatim: (combo.projectPath as NSString).abbreviatingWithTildeInPath)
                        .font(.caption2.monospaced())
                        .foregroundStyle(Palette.inkTertiary)
                        .truncationMode(.middle)
                }
            }
            Image(systemName: "arrow.up.right")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(Palette.inkTertiary)
                .accessibilityHidden(true)
        } action: {
            Task { await createFromCombo(combo) }
        }
        .disabled(isCreating)
        .accessibilityLabel(Text(combo.title))
        .accessibilityHint(Text("session.new.recent.hint"))
        .contextMenu {
            Button("session.new.quick.remove", role: .destructive) { deleteCombo(combo) }
        }
    }

    /// The project name already says where; the path only tells apart two
    /// rows that would otherwise read the same.
    private func needsPath(_ combo: RecentSessionCombo) -> Bool {
        !combo.projectPath.isEmpty && visibleRecentCombos.contains { $0.id != combo.id && $0.title == combo.title }
    }
    #endif

    private func loadOptions() async {
        #if DEBUG
        if let seed = inspectionSeed {
            options.seedForInspection(
                runtimes: seed.runtimes,
                projects: seed.projects,
                selectedRuntime: seed.selectedRuntime,
                selectedProject: seed.selectedProject
            )
            recentCombos = seed.recentCombos
            return
        }
        #endif
        loadRecentCombos()
        errorMessage = nil
        await options.load { method in
            guard let client = appModel.client, appModel.connectedHostID == host.hostID else {
                throw RemoteCallError(code: "not_connected", message: String(localized: "error.not_connected"), hint: "")
            }
            return try await client.call(method)
        }
        // Both clients start from the most recent still-usable combination.
        if let combo = visibleRecentCombos.first(where: { combo in
            options.projects.contains { $0.path == combo.projectPath }
        }) {
            options.selectedRuntime = combo.runtimeID
            options.selectedProject = combo.projectPath
        }
        if !preferredProject.isEmpty, options.projects.contains(where: { $0.path == preferredProject }) {
            options.selectedProject = preferredProject
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectNewSessionProjects") {
            #if os(macOS)
            showProjects = true
            #else
            navigationPath = [.projects]
            #endif
        }
        // Creation inspection fires once per process: a rebuilt window
        // reopening the sheet must not create the session again.
        let arguments = ProcessInfo.processInfo.arguments
        if !Self.inspectedCreation, arguments.contains("-CorralInspectCreateSession") {
            Self.inspectedCreation = true
            await create()
        }
        if !Self.inspectedCreation, arguments.contains("-CorralInspectCreateRecentSession"), let combo = visibleRecentCombos.first {
            Self.inspectedCreation = true
            await createFromCombo(combo)
        }
        #endif
    }

    private func create() async {
        guard canStart else { return }
        #if os(macOS)
        let projectName = selectedProject?.name
        #else
        let projectName = options.projects.first { $0.path == options.selectedProject }?.name
        #endif
        let selectedEntry = options.runtimes.first { $0.id == options.selectedRuntime }
        await createSession(
            runtimeID: options.selectedRuntime,
            runtimeName: selectedEntry?.name,
            baseRuntimeID: selectedEntry?.isCustom == true ? selectedEntry?.effectiveBaseRuntimeID : nil,
            projectPath: options.selectedProject,
            projectName: projectName
        )
    }

    /// One-tap create for an installed runtime using a remembered project.
    private func createFromCombo(_ combo: RecentSessionCombo) async {
        guard visibleRecentCombos.contains(where: { $0.id == combo.id }) else { return }
        await createSession(
            runtimeID: combo.runtimeID,
            runtimeName: combo.runtimeName,
            baseRuntimeID: combo.baseRuntimeID,
            projectPath: combo.projectPath,
            projectName: combo.projectName,
            comboID: combo.id
        )
    }


    @ViewBuilder
    private var creationRecovery: some View {
        if let record = unconfirmedCreation {
            Button("session.new.start_another") {
                Task {
                    guard !isCreating else { return }
                    do {
                        try PendingSessionCreationStore.remove(record)
                        unconfirmedCreation = nil
                        await createSession(
                            runtimeID: record.runtimeID, runtimeName: nil,
                            projectPath: record.cwd, projectName: nil
                        )
                    } catch { errorMessage = error.localizedDescription }
                }
            }
            .disabled(isCreating)
        }
    }

    private func createSession(
        runtimeID: String,
        runtimeName: String?,
        baseRuntimeID: String? = nil,
        projectPath: String,
        projectName: String?,
        comboID: String? = nil
    ) async {
        guard !isCreating else { return }
        let operationID = hapticScope.beginOperation()
        isCreating = true
        creatingComboID = comboID
        errorMessage = nil
        unconfirmedCreation = nil
        defer { isCreating = false; creatingComboID = nil }
        guard let client = appModel.client, appModel.connectedHostID == host.hostID else {
            errorMessage = String(localized: "error.not_connected")
            HapticFeedback.shared.emit(.error, operationID: operationID, scope: hapticScope)
            return
        }
        do {
            let session = try await SessionCreationCoordinator.create(
                hostID: host.hostID, runtimeID: runtimeID, cwd: projectPath,
                supportsReceipts: client.hostCapabilities.sessionCreateReceipts,
                call: { method, params in try await client.call(method, params: params) }
            )
            guard !Task.isCancelled, appModel.client === client,
                  appModel.connectedHostID == host.hostID else { return }
            unconfirmedCreation = nil
            RecentSessionComboStore.record(
                hostID: host.hostID,
                runtimeID: runtimeID,
                runtimeName: runtimeName,
                baseRuntimeID: baseRuntimeID,
                projectPath: projectPath,
                projectName: projectName
            )
            HapticFeedback.shared.emit(.success, operationID: operationID, scope: hapticScope)
            onCreated(session)
            dismiss()
        } catch let error as SessionCreationError {
            if case let .unconfirmed(record, _) = error { unconfirmedCreation = record }
            errorMessage = error.localizedDescription
            HapticFeedback.shared.failure(error, operationID: operationID, scope: hapticScope)
        } catch let error as RemoteCallError {
            errorMessage = error.message
            HapticFeedback.shared.failure(error, operationID: operationID, scope: hapticScope)
        } catch {
            errorMessage = error.localizedDescription
            HapticFeedback.shared.failure(error, operationID: operationID, scope: hapticScope)
        }
    }

    /// Removes one remembered combo through its native context menu.
    /// State updates immediately so it vanishes without reopening the sheet;
    /// the store write follows.
    private func deleteCombo(_ combo: RecentSessionCombo) {
        recentCombos.removeAll { $0.id == combo.id }
        RecentSessionComboStore.remove(hostID: host.hostID, comboID: combo.id)
    }

    /// Combos remembered before a runtime went dormant stay on disk but never
    /// surface as a start. Custom runtime combos are kept here and filtered
    /// against `usableRuntimes` once `runtimes.list` finishes loading.
    private func loadRecentCombos() {
        #if DEBUG
        if let seed = inspectionSeed {
            recentCombos = seed.recentCombos
            return
        }
        #endif
        recentCombos = RecentSessionComboStore.load(hostID: host.hostID)
            .filter { !ActiveRuntimeVisibility.isDormant(runtime: $0.runtimeID, key: nil) }
    }
}

/// Pages pushed inside the New Session sheet (iPhone).
enum NewSessionRoute: Hashable {
    case projects
}

#if os(macOS)
/// Wrapping flow layout for the Mac New Session project pills and trailing More picker.
private struct MacNewSessionProjectFlow: Layout {
    var horizontalSpacing: CGFloat
    var verticalSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrangement(width: bounds.width, subviews: subviews)
        for (subview, frame) in zip(subviews, layout.frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrangement(width: CGFloat?, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let idealSizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let naturalWidth = idealSizes.reduce(0) { $0 + $1.width }
            + CGFloat(max(0, subviews.count - 1)) * horizontalSpacing
        let available = width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? naturalWidth
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for (subview, ideal) in zip(subviews, idealSizes) {
            let size = subview.sizeThatFits(ProposedViewSize(width: min(ideal.width, available), height: nil))
            if x > 0 && x + size.width > available + 0.5 {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: available, height: y + rowHeight), frames)
    }
}

/// Hidden measurement layout that counts how many candidate project pills fit
/// across `maxRows` rows alongside the trailing More pill using real SwiftUI sizes.
private struct MacNewSessionProjectFitLayout: Layout {
    var maxRows: Int
    var horizontalSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: 1)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count >= 2 else { return }
        let candidateCount = subviews.count - 2
        let moreWidth = subviews[candidateCount].sizeThatFits(.unspecified).width
        let available = max(0, bounds.width)
        var fitted = 0
        var row = 0
        var x: CGFloat = 0
        let lastRowLimit = max(0, available - moreWidth - horizontalSpacing)

        for index in 0..<candidateCount {
            let chipWidth = min(subviews[index].sizeThatFits(.unspecified).width, available)
            let rowLimit = row == maxRows - 1 ? lastRowLimit : available
            let nextX = x == 0 ? chipWidth : x + horizontalSpacing + chipWidth
            if nextX <= rowLimit + 0.5 {
                fitted += 1
                x = nextX
            } else if row + 1 < maxRows {
                row += 1
                if chipWidth <= lastRowLimit + 0.5 {
                    fitted += 1
                    x = chipWidth
                } else {
                    break
                }
            } else {
                break
            }
        }

        for index in 0...candidateCount {
            subviews[index].place(at: bounds.origin, anchor: .topLeading, proposal: .zero)
        }
        subviews[candidateCount + 1].place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: CGFloat(fitted), height: 1)
        )
    }
}
#endif

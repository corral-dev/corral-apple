import SwiftUI
import QuickLook
import UniformTypeIdentifiers

struct DraftImageAttachment: Identifiable, Equatable {
    let id: UUID
    let base64: String
    let preview: PlatformImage
    /// Retained after an ambiguous delivery so an explicit retry is idempotent.
    var commandID: String? = nil

    static func == (lhs: DraftImageAttachment, rhs: DraftImageAttachment) -> Bool {
        lhs.id == rhs.id && lhs.base64 == rhs.base64 && lhs.commandID == rhs.commandID
    }
}

struct DraftFileAttachment: Identifiable, Equatable {
    let id: UUID
    let name: String
    let data: Data
    var commandID: String? = nil
    var isPastedText: Bool = false

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
    }
}

struct ComposerBar: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.sessionTextScale) private var sessionTextScale
    @Binding var text: String
    @Binding var attachments: [DraftImageAttachment]
    @Binding var fileAttachments: [DraftFileAttachment]
    var isBusy = false
    /// When true, focus the field once after appear (new-session path only).
    var autoFocus = false
    /// Non-zero moves the caret into the field, on mount and on every change
    /// (a Mac pane was selected); zero leaves focus alone.
    var focusRequest = 0
    /// Reports the field gaining or losing keyboard focus.
    var onFocusChange: ((Bool) -> Void)? = nil
    /// This session's own prompts, oldest first, recalled with Up / Down.
    var history: [String] = []
    /// Set while the assistant runs and the host can interrupt it; an empty
    /// composer then shows stop in place of send.
    var onStop: (() -> Void)? = nil
    /// The interrupt is in flight: stop stays, quiet and disabled.
    var isStopping = false
    #if DEBUG
    /// Isolated native-editing regression trigger; never exposed by production UI.
    var inspectionSubmitRequest = 0
    #endif
    var showsFollowUpContextAction = false
    /// Quiet read-only model + reasoning effort label (e.g. `Opus 4.6 · High`).
    var modelParts: ComposerModelParts? = nil
    /// Optional interactive model/effort catalog when the host supports switching on a writable pairing.
    var modelCatalog: SessionModelsResponse? = nil
    var currentModelRaw: String? = nil
    var currentEffortRaw: String? = nil
    var isSwitchingModel = false
    var onSelectModel: ((String) -> Void)? = nil
    var onSelectEffort: ((String) -> Void)? = nil
    var onSelectModelAndEffort: ((String?, String?) -> Void)? = nil
    /// Whether the connected host accepts `input.file` so oversized plain-text pastes can auto-collapse.
    var canCollapseLargePaste = false
    /// Completion popup keyboard routing (when `/` or `@` menu is visible).
    var hasActiveCompletions = false
    var onAcceptCompletion: (() -> Bool)? = nil
    var onMoveCompletion: ((_ delta: Int) -> Bool)? = nil
    var onDismissCompletion: (() -> Void)? = nil
    var onSend: (_ text: String, _ images: [DraftImageAttachment], _ files: [DraftFileAttachment]) -> Void
    var onFollowUp: ((_ text: String, _ images: [DraftImageAttachment], _ files: [DraftFileAttachment]) -> Void)? = nil
    var onRecallQueued: (() -> Bool)? = nil

    @FocusState private var focused: Bool
    @State private var showFileImporter = false
    @State private var didAutoFocus = false
    @State private var macFocusTrigger = 0
    @State private var recall = ComposerHistory()
    @State private var quickLookURL: URL?
    #if os(iOS)
    @State private var floatingPreview: FloatingImagePreviewItem?
    #endif
    @State private var openingImageID: UUID?
    @State private var previewFailed = false
    @State private var attachmentError: String?
    @State private var isDictatingHere = false
    @State private var dictationPrefix = ""
    @State private var dictationSnapshot = VoiceInputSnapshot()
    @State private var dictationSessionToken: UInt64 = 0
    @State private var voiceStopBaselineText: String?
    @State private var showVoiceSetupSheet = false
    @State private var pendingVoiceSubmit: PendingVoiceSubmit?

    private enum PendingVoiceSubmit {
        case send
        case followUp
    }
    @State private var showModelPicker = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.composerRecedes) private var recedes

    private static let maxAttachments = ComposerSendPolicy.maxAttachments
    private static let maxImageBytes = 8 * 1024 * 1024
    private static let standardRasterExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff"
    ]
    private static let sendVisual: CGFloat = 32
    /// Trailing gap between the voice control and send/stop circle: matches the
    /// 44-point minimum hit-target pitch (`32 + 12`) so their expanded touch
    /// targets never overlap and both idle and recording states breathe cleanly.
    static let trailingActionSpacing: CGFloat = Space.md
    /// Recording capsule width: seven meter bars with even inner padding at the send height.
    private static let voiceRecordingWidth: CGFloat = 58
    static let maxInputLines = 10
    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.composer * interfaceScale, style: .continuous)
    }

    private var totalAttachmentCount: Int {
        attachments.count + fileAttachments.count
    }

    private var canSend: Bool {
        ComposerSendPolicy.canSend(
            text: text,
            attachmentCount: totalAttachmentCount,
            isBusy: isBusy
        ) || (isDictatingHere && !isBusy)
    }

    private var showsStop: Bool {
        !isDictatingHere && onStop != nil && ComposerSendPolicy.showsStop(
            text: text,
            attachmentCount: totalAttachmentCount,
            isRunning: true
        )
    }

    private var canAttachMore: Bool {
        ComposerSendPolicy.canStartAction(isBusy: isBusy)
            && totalAttachmentCount < Self.maxAttachments
    }

    var body: some View {
        card
            .chatReadableColumn()
            // Same page margin as the conversation so the card’s left and right
            // edges line up with the bubbles, not sit wider than them.
            .interfacePadding(.horizontal, Space.base)
            .interfacePadding(.top, Space.sm)
            .interfacePadding(.bottom, Space.sm)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: totalAttachmentCount)
            .task(id: autoFocus) {
                guard autoFocus, !didAutoFocus else { return }
                // Focus belongs to this mounted composer, not a delayed window task.
                await Task.yield()
                guard !Task.isCancelled else { return }
                #if os(macOS)
                macFocusTrigger &+= 1
                #else
                focused = true
                #endif
                didAutoFocus = true
            }
            // Also runs on mount, so a pane selected before its composer
            // existed (new pane, terminal → chat) still receives the caret.
            .task(id: focusRequest) {
                guard focusRequest != 0 else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                #if os(macOS)
                macFocusTrigger &+= 1
                #else
                focused = true
                #endif
            }
            #if !os(macOS)
            .onChange(of: focused) { _, isFocused in onFocusChange?(isFocused) }
            #endif
            .quickLookPreview($quickLookURL)
            #if os(iOS)
            .floatingImagePreview($floatingPreview)
            #endif
            .onChange(of: quickLookURL) { oldURL, newURL in
                if let oldURL, oldURL != newURL {
                    DraftImagePreview.remove(oldURL)
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                guard case .success(let urls) = result else { return }
                addFileURLs(urls)
            }
            .alert("composer.preview_failed", isPresented: $previewFailed) {
                Button("action.ok", role: .cancel) {}
            }
            .onDisappear {
                openingImageID = nil
                if let quickLookURL { DraftImagePreview.remove(quickLookURL) }
                quickLookURL = nil
                #if os(iOS)
                floatingPreview = nil
                #endif
            }
            #if DEBUG
            .onChange(of: inspectionSubmitRequest) { _, request in
                if request > 0 { sendDraft() }
            }
            #if os(macOS)
            .task { await replayInspectionKeys() }
            #endif
            .task {
                let arguments = ProcessInfo.processInfo.arguments
                let inspectImage = arguments.contains("-CorralInspectDraftImage")
                let inspectFile = arguments.contains("-CorralInspectDraftFile")
                guard inspectImage || inspectFile else { return }
                if attachments.isEmpty {
                    let fixtures = arguments.contains("-CorralInspectDraftMultiImage")
                        ? DraftImageInspection.attachments()
                        : [DraftImageInspection.attachment()].compactMap { $0 }
                    if let first = fixtures.first {
                        attachments = fixtures
                        if arguments.contains("-CorralInspectDraftImageOpen") {
                            try? await Task.sleep(for: .milliseconds(600))
                            guard !Task.isCancelled else { return }
                            openImagePreview(first)
                        }
                    }
                }
                if inspectFile, fileAttachments.isEmpty {
                    fileAttachments = [
                        DraftFileAttachment(
                            id: UUID(),
                            name: "spec.pdf",
                            data: Data(repeating: 0x25, count: 14_336)
                        )
                    ]
                }
                text = ProcessInfo.processInfo.environment["CORRAL_INSPECT_DRAFT_TEXT"] ?? "Draft preserved"
            }
            #endif
    }

    /// Compact two-row card: one line of text, a small gap, then plus and send
    /// on the bottom edge. Do not inflate the field into a tall empty well.
    /// The action row is only the 32-point visuals — no extra band under the
    /// buttons. Tapping anywhere on the card focuses the field.
    private var card: some View {
        VStack(alignment: .leading, spacing: Space.sm * interfaceScale) {
            if !attachments.isEmpty || !fileAttachments.isEmpty {
                attachmentStrip
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }

            if let attachmentError {
                Text(verbatim: attachmentError)
                    .interfaceFont(.caption)
                    .foregroundStyle(Palette.danger)
            }

            textField
                .interfaceFrame(maxWidth: .infinity, alignment: .topLeading)
                .contentShape(Rectangle())

            actionRow
        }
        .interfacePadding(.horizontal, Space.base)
        .interfacePadding(.top, Space.base)
        .interfacePadding(.bottom, Space.sm)
        .modifier(ComposerMaterial(shape: cardShape))
        // Another Mac pane holds the keys: this card steps back until its pane is focused.
        .opacity(recedes ? 0.5 : 1)
        .contentShape(cardShape)
        .onTapGesture {
            #if os(macOS)
            macFocusTrigger &+= 1
            #else
            focused = true
            #endif
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.surface")
        // Arbitrary files & images dragged in attach like picked ones.
        .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
            addAttachments(from: providers)
            return !providers.isEmpty
        }
        #if os(macOS)
        .focusEffectDisabled()
        .onPasteCommand(of: [.fileURL, .image]) { providers in
            addAttachments(from: providers)
        }
        #endif
    }

    @ViewBuilder
    private var textField: some View {
        #if os(macOS)
        MacComposerTextView(
            text: $text,
            placeholder: String(localized: "composer.placeholder"),
            font: Typography.sessionUIFont(.bubbleBody, scale: sessionTextScale * interfaceScale),
            textColor: NSColor(Palette.inkPrimary),
            accessibilityLabel: String(localized: "composer.placeholder"),
            focusTrigger: macFocusTrigger,
            maxLines: Self.maxInputLines,
            onSubmit: {
                if hasActiveCompletions, onAcceptCompletion?() == true { return }
                sendDraft()
            },
            onFollowUp: followUpDraft,
            onArrowHistory: { isUp in
                if hasActiveCompletions, onMoveCompletion?(isUp ? -1 : 1) == true { return true }
                return recallHistory(older: isUp) == .handled
            },
            onRecallQueued: recallQueuedIfEmpty,
            onPasteFileURLs: { urls in addFileURLs(urls) },
            onPasteImageData: { data in addImageData([data]) },
            onPasteLargeText: { pasted in stageLargePaste(pasted) },
            onFocusChange: { isFocused in onFocusChange?(isFocused) },
            onTab: {
                guard hasActiveCompletions else { return false }
                return onAcceptCompletion?() == true
            },
            onEscape: {
                if hasActiveCompletions {
                    onDismissCompletion?()
                } else if isDictatingHere {
                    cancelVoiceDictation()
                }
            }
        )
        .accessibilityIdentifier("composer.input")
        .background { MacComposerInputAnchor() }
        #else
        TextField("composer.placeholder", text: $text, axis: .vertical)
            .accessibilityIdentifier("composer.input")
            .sessionFont(.bubbleBody)
            .textFieldStyle(.plain)
            .lineLimit(1 ... Self.maxInputLines)
            .focused($focused)
            .submitLabel(.send)
            .onSubmit {
                if hasActiveCompletions, onAcceptCompletion?() == true { return }
                sendDraft()
            }
            .onKeyPress(.return, phases: .down) { press in
                guard press.modifiers == .option else { return .ignored }
                followUpDraft()
                return .handled
            }
            .onKeyPress(.tab, phases: .down) { _ in
                guard hasActiveCompletions, onAcceptCompletion?() == true else { return .ignored }
                return .handled
            }
            .onKeyPress(.escape, phases: .down) { _ in
                guard hasActiveCompletions else { return .ignored }
                onDismissCompletion?()
                return .handled
            }
            .onKeyPress(.upArrow, phases: .down) { press in
                if hasActiveCompletions, onMoveCompletion?(-1) == true { return .handled }
                if press.modifiers == .option, recallQueuedIfEmpty() { return .handled }
                return recallHistory(older: true)
            }
            .onKeyPress(.downArrow, phases: .down) { _ in
                if hasActiveCompletions, onMoveCompletion?(1) == true { return .handled }
                return recallHistory(older: false)
            }
            .background {
                NativeComposerPasteAnchor(
                    onAttachment: { provider in addAttachments(from: [provider]) },
                    onPasteLargeText: { pasted in stageLargePaste(pasted) }
                )
            }
        #endif
    }

    @ViewBuilder
    private var attachButton: some View {
        #if os(macOS)
        Button {
            showFileImporter = true
        } label: {
            Image(systemName: "plus")
                .interfaceFont(.title2.weight(.medium))
                .interfaceFrame(width: Self.sendVisual, height: Self.sendVisual)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .help(Text("composer.attach"))
        .accessibilityLabel(Text("composer.attach"))
        #else
        ImagePickerButton(
            isEnabled: canAttachMore,
            onPicked: { base64, preview in
                guard canAttachMore else { return }
                attachmentError = nil
                attachments.append(
                    DraftImageAttachment(id: UUID(), base64: base64, preview: preview)
                )
            },
            onChooseFiles: {
                showFileImporter = true
            }
        )
        #endif
    }

    private var actionRow: some View {
        HStack(alignment: .center, spacing: Space.xs * interfaceScale) {
            attachButton
            .foregroundStyle(canAttachMore ? Color.primary : Color.secondary.opacity(0.45))
            .interfaceFrame(width: Self.sendVisual, height: Self.sendVisual)
            .modifier(ComposerHitTarget(visual: Self.sendVisual))
            .disabled(!canAttachMore)

            if let resolvedModelParts {
                modelControl(parts: resolvedModelParts)
            }

            Spacer(minLength: 0)

            HStack(alignment: .center, spacing: Self.trailingActionSpacing * interfaceScale) {
                if VoiceInputPluginRegistry.shared.isEnabled {
                    voiceButton
                }

                sendButton
            }
        }
        .interfaceFrame(minHeight: Self.sendVisual)
    }

    private var effectiveModelKey: String? {
        currentModelRaw ?? modelCatalog?.currentModel
    }

    private var effectiveEffortKey: String? {
        currentEffortRaw ?? modelCatalog?.currentEffort
    }

    private var resolvedModelParts: ComposerModelParts? {
        if let modelParts { return modelParts }
        if let fallback = ComposerModelFormatter.parts(
            model: effectiveModelKey,
            reasoningLevel: effectiveEffortKey
        ) {
            return fallback
        }
        if canOpenModelMenu {
            return ComposerModelParts(
                model: String(localized: "composer.model_section"),
                effort: nil
            )
        }
        return nil
    }

    private var canOpenModelMenu: Bool {
        guard let catalog = modelCatalog,
              onSelectModelAndEffort != nil || onSelectModel != nil || onSelectEffort != nil else {
            return false
        }
        let hasModels = catalog.canSwitchModel && catalog.models.count > 1
            && (onSelectModelAndEffort != nil || onSelectModel != nil)
        let hasEfforts = catalog.canSwitchEffort
            && (catalog.effortsForModel(effectiveModelKey).count > 1
                || catalog.models.contains(where: { $0.efforts.count > 1 }))
            && (onSelectModelAndEffort != nil || onSelectEffort != nil)
        return hasModels || hasEfforts
    }

    private func menuTitle(for option: SessionModelOption, duplicateNames: Set<String>) -> String {
        let short = ComposerModelFormatter.shortenModel(option.label)
        if duplicateNames.contains(short.lowercased()), let provider = option.provider, !provider.isEmpty {
            return "\(short) (\(provider))"
        }
        return short
    }

    @ViewBuilder
    private func modelControl(parts: ComposerModelParts) -> some View {
        let label = HStack(alignment: .center, spacing: 4 * interfaceScale) {
            Text(verbatim: parts.model)
                .interfaceFont(.subheadline.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(Palette.inkSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            if let effort = parts.effort, !effort.isEmpty {
                Text(verbatim: "·")
                    .interfaceFont(.subheadline)
                    .foregroundStyle(Palette.inkTertiary)
                    .fixedSize()
                Text(verbatim: effort)
                    .interfaceFont(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            if canOpenModelMenu {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5 * interfaceScale, weight: .semibold))
                    .foregroundStyle(Palette.inkTertiary)
                    .padding(.leading, 1)
            }
        }
        .interfaceFrame(minHeight: Self.sendVisual)
        .padding(.trailing, Space.xs * interfaceScale)
        .contentShape(Rectangle())

        if canOpenModelMenu, let catalog = modelCatalog {
            #if os(iOS)
            // On iOS, `arrowEdge` sets `UIPopoverArrowDirection` (the edge of the popover
            // carrying the arrow): `.bottom` puts the arrow at the bottom so the popover
            // opens upward above the composer and system keyboard.
            let modelPopoverArrowEdge: Edge = .bottom
            #else
            // On macOS, `arrowEdge` sets the edge of the attachment anchor: `.top` opens
            // the popover above the composer bar.
            let modelPopoverArrowEdge: Edge = .top
            #endif
            Button {
                showModelPicker.toggle()
            } label: {
                label
            }
            .buttonStyle(.plain)
            .disabled(isBusy || isSwitchingModel)
            .opacity(isSwitchingModel ? 0.55 : 1)
            .popover(isPresented: $showModelPicker, arrowEdge: modelPopoverArrowEdge) {
                ComposerModelPickerPopover(
                    catalog: catalog,
                    currentModelRaw: effectiveModelKey,
                    currentEffortRaw: effectiveEffortKey,
                    onApply: { model, effort in
                        if let onSelectModelAndEffort {
                            onSelectModelAndEffort(model, effort)
                        } else if let model {
                            onSelectModel?(model)
                        } else if let effort {
                            onSelectEffort?(effort)
                        }
                    },
                    onDismiss: { showModelPicker = false }
                )
                .presentationCompactAdaptation(.popover)
            }
            .accessibilityIdentifier("composer.model_label")
        } else {
            label
                .accessibilityIdentifier("composer.model_label")
        }
    }

    private func isCurrentModel(_ option: SessionModelOption) -> Bool {
        modelCatalog?.isCurrentModel(option, currentModel: effectiveModelKey) == true
    }

    private var voiceButton: some View {
        let isRecording = isDictatingHere
        let level = isRecording ? CGFloat(min(max(dictationSnapshot.rmsLevel, 0), 1)) : 0
        let energy = isRecording ? CGFloat(pow(min(Double(level) * 2.8, 1.0), 0.48)) : 0
        let label: LocalizedStringKey = isRecording ? "voice.input.stop" : "voice.input.start"
        return Button {
            toggleVoiceDictation()
        } label: {
            Group {
                if isRecording {
                    VoiceInputMeter(level: dictationSnapshot.rmsLevel, barCount: 7, maxBarHeight: 22)
                        .transition(.opacity.combined(with: .scale(scale: 0.6)))
                } else {
                    Image(systemName: "mic")
                        .transition(.opacity.combined(with: .scale(scale: 0.6)))
                }
            }
            .interfaceFont(.body.weight(.medium))
            .foregroundStyle(isRecording ? Palette.danger : Color.primary)
            .interfaceFrame(width: isRecording ? Self.voiceRecordingWidth : Self.sendVisual, height: Self.sendVisual)
            .background {
                // Soft tinted capsule: recording reads as red without a loud solid disc,
                // and the level only deepens the tint inside the control's own bounds.
                Capsule(style: .continuous)
                    .fill(Palette.danger.opacity(isRecording ? 0.16 + 0.12 * energy : 0))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: energy)
            }
            .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.82), value: isRecording)
        }
        .buttonStyle(PressableButtonStyle())
        .modifier(ComposerHitTarget(visual: Self.sendVisual))
        .disabled(isBusy && !isRecording)
        .accessibilityIdentifier("composer.voice")
        .accessibilityLabel(Text(label))
        #if os(macOS)
        .help(Text(label))
        #endif
        .onChange(of: VoiceInputPluginRegistry.shared.composerToggleRequest) { _, _ in
            guard !recedes else { return }
            toggleVoiceDictation()
        }
        .task {
            VoiceInputPluginRegistry.shared.plugin.warmUp()
        }
        .sheet(isPresented: $showVoiceSetupSheet) {
            AccountPluginRegistry.shared.plugin.makeUpgradeSheet()
        }
        .onDisappear {
            cancelVoiceDictation()
        }
    }

    private func toggleVoiceDictation() {
        let registry = VoiceInputPluginRegistry.shared
        guard registry.isEnabled else { return }
        let plugin = registry.plugin
        if isDictatingHere {
            // Immediately restore the mic icon with zero spinner while letting any
            // in-flight trailing words settle silently in the background.
            pendingVoiceSubmit = nil
            voiceStopBaselineText = text
            isDictatingHere = false
            dictationSnapshot = VoiceInputSnapshot()
            plugin.stopDictation()
            return
        }
        pendingVoiceSubmit = nil
        guard plugin.isEntitled else {
            showVoiceSetupSheet = true
            return
        }
        dictationSessionToken &+= 1
        let token = dictationSessionToken
        voiceStopBaselineText = nil
        dictationPrefix = text
        isDictatingHere = true
        dictationSnapshot = VoiceInputSnapshot(phase: .connecting)
        plugin.startDictation(
            contextSummary: nil,
            onChange: { snap in
                guard dictationSessionToken == token else { return }
                let previousText = dictationSnapshot.combinedText
                guard isDictatingHere else {
                    if !snap.isActive {
                        pendingVoiceSubmit = nil
                        voiceStopBaselineText = nil
                    }
                    return
                }
                dictationSnapshot = snap
                let stillRecording = snap.phase == .connecting || snap.phase == .listening
                isDictatingHere = stillRecording
                guard stillRecording else {
                    if !snap.isActive {
                        pendingVoiceSubmit = nil
                    }
                    return
                }
                if snap.combinedText != previousText {
                    text = mergedVoiceDraft(prefix: dictationPrefix, spoken: snap.combinedText)
                }
            },
            onCommit: { finalText in
                guard dictationSessionToken == token else { return }
                let baseline = voiceStopBaselineText
                voiceStopBaselineText = nil
                let wasStillRecording = isDictatingHere
                isDictatingHere = false
                dictationSnapshot = VoiceInputSnapshot()
                if !finalText.isEmpty, wasStillRecording || baseline == nil || text == baseline {
                    let merged = mergedVoiceDraft(prefix: dictationPrefix, spoken: finalText)
                    // Never roll back already-displayed text to a strict shorter prefix on background commit.
                    if wasStillRecording || baseline == nil || merged.count >= text.count || !text.hasPrefix(merged) {
                        text = merged
                    }
                }
                if let mode = pendingVoiceSubmit {
                    pendingVoiceSubmit = nil
                    performSubmit(mode)
                }
            }
        )
    }

    private func cancelVoiceDictation() {
        pendingVoiceSubmit = nil
        voiceStopBaselineText = nil
        dictationSessionToken &+= 1
        let wasActive = isDictatingHere
        isDictatingHere = false
        dictationSnapshot = VoiceInputSnapshot()
        if wasActive || VoiceInputPluginRegistry.shared.plugin.snapshot.isActive {
            VoiceInputPluginRegistry.shared.plugin.cancelDictation()
        }
    }

    private func mergedVoiceDraft(prefix: String, spoken: String) -> String {
        guard !spoken.isEmpty else { return prefix }
        let trimmedPrefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrefix.isEmpty else { return spoken }
        guard !prefix.hasSuffix(" "), !prefix.hasSuffix("\n"),
              let lastScalar = prefix.unicodeScalars.last,
              let firstScalar = spoken.unicodeScalars.first else {
            return prefix + spoken
        }
        let needsSpace = !Self.isCJKOrPunctuation(lastScalar) && !Self.isCJKOrPunctuation(firstScalar)
        return needsSpace ? "\(prefix) \(spoken)" : "\(prefix)\(spoken)"
    }

    private static func isCJKOrPunctuation(_ scalar: UnicodeScalar) -> Bool {
        if CharacterSet.punctuationCharacters.contains(scalar) || CharacterSet.whitespacesAndNewlines.contains(scalar) {
            return true
        }
        switch scalar.value {
        case 0x3000...0x30FF, // CJK symbols, Hiragana, Katakana
             0x3400...0x4DBF, // CJK Unified Ideographs Extension A
             0x4E00...0x9FFF, // CJK Unified Ideographs
             0xF900...0xFAFF, // CJK Compatibility Ideographs
             0xFF00...0xFFEF: // Fullwidth forms
            return true
        default:
            return false
        }
    }

    /// Send, or stop while the assistant runs and nothing is drafted.
    private var sendButton: some View {
        let stop = showsStop
        let active = stop ? !isStopping && !isBusy : canSend
        let label: LocalizedStringKey = stop ? "composer.stop" : "composer.send"
        let identifier: String = stop ? "composer.stop" : "composer.send"
        let fill: Color = active ? Palette.accent : Color(.quaternarySystemFill)
        return Button {
            if stop { stopTurn() } else { sendDraft() }
        } label: {
            Image(systemName: stop ? "stop.fill" : "arrow.up")
                .contentTransition(.symbolEffect(.replace))
                // Stop sits one step below the send-arrow size: subheadline
                // (15pt) keeps the square at ~0.39 of the 32pt circle
                // (footnote ~0.34 read too small, body ~0.45 too chunky;
                // measured 2026-10-12). A text style, so Mac interface zoom
                // scales it exactly like the arrow.
                .interfaceFont(stop ? .subheadline.weight(.bold) : .body.weight(.bold))
                .foregroundStyle(active ? Palette.onAccent : Color.secondary)
                .interfaceFrame(width: Self.sendVisual, height: Self.sendVisual)
                .background(Circle().fill(fill))
        }
        .buttonStyle(PressableButtonStyle())
        .modifier(ComposerHitTarget(visual: Self.sendVisual))
        .disabled(!active)
        .accessibilityIdentifier(identifier)
        #if os(macOS)
        .help(Text(label))
        #else
        // Hardware keyboard on iPad (owner request 2026-11-01). A ⌘ chord
        // never reaches an input method, so marked text is never sent; plain
        // Return keeps the touch keyboard's behavior. Stop is never bound.
        .keyboardShortcut(stop ? nil : KeyboardShortcut(.return, modifiers: .command))
        #endif
        .accessibilityLabel(Text(label))
        .contextMenu {
            if !stop && showsFollowUpContextAction && canSend && onFollowUp != nil {
                Button {
                    followUpDraft()
                } label: {
                    Label("composer.followup.queue_action", systemImage: "clock.arrow.circlepath")
                }
            }
        }
    }

    private func stopTurn() {
        guard showsStop, !isStopping, !isBusy else { return }
        onStop?()
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.sm * interfaceScale) {
                ForEach(Array(attachments.enumerated()), id: \.element.id) { index, item in
                    attachmentChip(index: index, item: item)
                }
                ForEach(Array(fileAttachments.enumerated()), id: \.element.id) { index, item in
                    fileChip(index: index, item: item)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func fileChip(index: Int, item: DraftFileAttachment) -> some View {
        ZStack(alignment: .topTrailing) {
            Button { openFilePreview(item) } label: {
                HStack(spacing: Space.xs * interfaceScale) {
                    Image(systemName: draftFileIconName(for: item.name))
                        .interfaceFont(.title3)
                        .foregroundStyle(Palette.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: item.name)
                            .interfaceFont(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(verbatim: item.formattedSize)
                            .interfaceFont(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .interfacePadding(.horizontal, Space.sm)
                .interfaceFrame(minWidth: 110, maxWidth: 190, minHeight: 56, maxHeight: 56, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: Radius.md * interfaceScale, style: .continuous)
                        .fill(Color(.secondarySystemFill))
                )
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel(Text(verbatim: item.name))
            .disabled(openingImageID != nil)
            .contextMenu {
                if item.isPastedText, let rawText = String(data: item.data, encoding: .utf8) {
                    Button {
                        expandPastedAttachment(item, text: rawText)
                    } label: {
                        Label("composer.expand_pasted_text", systemImage: "text.alignleft")
                    }
                }
            }

            attachmentRemoveButton(label: "composer.remove_file") {
                fileAttachments.removeAll { $0.id == item.id }
            }
        }
    }

    private func stageLargePaste(_ pasted: String) -> Bool {
        guard canCollapseLargePaste, canAttachMore else { return false }
        guard let data = pasted.data(using: .utf8), data.count <= 20 * 1024 * 1024 else { return false }
        let name = ComposerLargePastePolicy.nextFilename(existingNames: fileAttachments.map(\.name))
        attachmentError = nil
        fileAttachments.append(
            DraftFileAttachment(id: UUID(), name: name, data: data, isPastedText: true)
        )
        return true
    }

    private func expandPastedAttachment(_ item: DraftFileAttachment, text pastedText: String) {
        fileAttachments.removeAll { $0.id == item.id }
        if text.isEmpty {
            text = pastedText
        } else {
            text.append("\n")
            text.append(pastedText)
        }
    }

    private func attachmentRemoveButton(label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color.black.opacity(0.55))
                .interfaceFont(.body)
                .interfaceFrame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .interfacePadding(Space.xs)
        .accessibilityLabel(Text(label))
    }

    private func draftFileIconName(for filename: String) -> String {
        switch (filename as NSString).pathExtension.lowercased() {
        case "pdf": return "doc.richtext"
        case "zip", "tar", "gz", "7z", "rar": return "doc.zipper"
        case "md", "markdown", "txt", "rtf", "log": return "doc.text"
        case "json", "yaml", "yml", "toml", "xml", "swift", "py", "ts", "tsx", "js", "rs", "go":
            return "curlybraces.square"
        default: return "doc.fill"
        }
    }

    private func attachmentChip(index: Int, item: DraftImageAttachment) -> some View {
        ZStack(alignment: .topTrailing) {
            Button { openImagePreview(item) } label: {
                Image(platformImage: item.preview)
                    .resizable()
                    .scaledToFill()
                    .interfaceFrame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.md * interfaceScale, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: Radius.md * interfaceScale, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    }
                    .overlay(alignment: .bottomLeading) {
                        Text("\(index + 1)")
                            .interfaceFont(.caption2.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .interfacePadding(.horizontal, 5)
                            .interfacePadding(.vertical, 2)
                            .background(Color.black.opacity(0.55), in: Capsule())
                            .interfacePadding(Space.xs)
                    }
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel(Text("composer.image_index \(index + 1)"))
            .accessibilityHint(Text("chat.image.open_hint"))
            .accessibilityIdentifier("composer.image.\(index)")
            .disabled(openingImageID != nil)

            attachmentRemoveButton(label: "composer.remove_image") {
                attachments.removeAll { $0.id == item.id }
            }
        }
        .interfaceFrame(width: 64, height: 64)
    }

    private func openImagePreview(_ item: DraftImageAttachment) {
        #if os(iOS)
        clearFocus()
        let initialIndex = attachments.firstIndex(where: { $0.id == item.id }) ?? 0
        let tempBox = DraftPreviewCleanupBox()
        let pages: [FloatingImagePage] = attachments.enumerated().map { index, attachment in
            let title = String(localized: "composer.image_index \(index + 1)")
            let base64 = attachment.base64
            let preview = attachment.preview
            return FloatingImagePage(
                key: attachment.id.uuidString,
                title: title,
                initialImage: preview
            ) {
                async let fileURL = DraftImagePreview.prepare(base64: base64)
                async let decoded = Task.detached(priority: .userInitiated) {
                    guard let data = Data(base64Encoded: base64) else { return nil as UIImage? }
                    return FloatingImagePreviewItem.decodeImage(data: data)
                }.value
                let preparedURL = await fileURL
                let fullImage = await decoded
                if Task.isCancelled {
                    if let preparedURL { DraftImagePreview.remove(preparedURL) }
                    return nil
                }
                if let preparedURL { tempBox.urls.append(preparedURL) }
                return FloatingImagePreviewItem.LoadedPayload(image: fullImage, fileURL: preparedURL)
            }
        }
        floatingPreview = FloatingImagePreviewItem(
            pages: pages,
            initialIndex: initialIndex,
            onDismiss: {
                tempBox.cleanUp()
            }
        )
        #else
        guard openingImageID == nil else { return }
        openingImageID = item.id
        Task {
            let url = await DraftImagePreview.prepare(base64: item.base64)
            guard openingImageID == item.id else {
                if let url { DraftImagePreview.remove(url) }
                return
            }
            openingImageID = nil
            guard attachments.contains(where: { $0.id == item.id }) else {
                if let url { DraftImagePreview.remove(url) }
                return
            }
            if let url {
                clearFocus()
                quickLookURL = url
            } else {
                previewFailed = true
            }
        }
        #endif
    }

    private func openFilePreview(_ item: DraftFileAttachment) {
        #if os(iOS)
        if FloatingImagePreviewItem.isPreviewableImage(filename: item.name) {
            clearFocus()
            let imageFiles = fileAttachments.filter { FloatingImagePreviewItem.isPreviewableImage(filename: $0.name) }
            let initialIndex = imageFiles.firstIndex(where: { $0.id == item.id }) ?? 0
            let tempBox = DraftPreviewCleanupBox()
            let pages: [FloatingImagePage] = imageFiles.map { file in
                let initial = FloatingImagePreviewItem.decodeImage(data: file.data)
                let name = file.name
                let data = file.data
                return FloatingImagePage(
                    key: file.id.uuidString,
                    title: name,
                    initialImage: initial
                ) {
                    let preparedURL = await DraftImagePreview.prepareFile(name: name, data: data)
                    if Task.isCancelled {
                        if let preparedURL { DraftImagePreview.remove(preparedURL) }
                        return nil
                    }
                    if let preparedURL { tempBox.urls.append(preparedURL) }
                    return FloatingImagePreviewItem.LoadedPayload(image: initial, fileURL: preparedURL)
                }
            }
            floatingPreview = FloatingImagePreviewItem(
                pages: pages,
                initialIndex: initialIndex,
                onDismiss: {
                    tempBox.cleanUp()
                }
            )
            return
        }
        #endif
        guard openingImageID == nil else { return }
        openingImageID = item.id
        Task {
            let url = await DraftImagePreview.prepareFile(name: item.name, data: item.data)
            guard openingImageID == item.id else {
                if let url { DraftImagePreview.remove(url) }
                return
            }
            openingImageID = nil
            guard fileAttachments.contains(where: { $0.id == item.id }) else {
                if let url { DraftImagePreview.remove(url) }
                return
            }
            if let url {
                clearFocus()
                quickLookURL = url
            } else {
                previewFailed = true
            }
        }
    }

    private func requestFocus() {
        #if os(macOS)
        macFocusTrigger &+= 1
        #else
        focused = true
        #endif
    }

    private func clearFocus() {
        #if os(macOS)
        NSApp.keyWindow?.makeFirstResponder(nil)
        #else
        focused = false
        #endif
    }

    private func sendDraft() {
        submitDraft(.send)
    }

    private func followUpDraft() {
        submitDraft(.followUp)
    }

    private func submitDraft(_ mode: PendingVoiceSubmit) {
        if isDictatingHere {
            // If the composer already has text or attachments, send immediately (0ms)
            // and retire dictation without letting cancel callbacks overwrite the draft.
            if ComposerSendPolicy.canSend(
                text: text,
                attachmentCount: totalAttachmentCount,
                isBusy: isBusy
            ) {
                pendingVoiceSubmit = nil
                voiceStopBaselineText = nil
                dictationSessionToken &+= 1
                isDictatingHere = false
                dictationSnapshot = VoiceInputSnapshot()
                VoiceInputPluginRegistry.shared.plugin.cancelDictation()
                performSubmit(mode)
                return
            }
            // Composer is still empty (user tapped Send right after speaking before text arrived):
            // restore mic icon immediately and auto-send as soon as the final transcript commits.
            pendingVoiceSubmit = mode
            voiceStopBaselineText = text
            isDictatingHere = false
            dictationSnapshot = VoiceInputSnapshot()
            let plugin = VoiceInputPluginRegistry.shared.plugin
            plugin.stopDictation()
            if !plugin.snapshot.isActive, let pending = pendingVoiceSubmit {
                pendingVoiceSubmit = nil
                isDictatingHere = false
                dictationSnapshot = VoiceInputSnapshot()
                performSubmit(pending)
            }
            return
        }
        performSubmit(mode)
    }

    private func performSubmit(_ mode: PendingVoiceSubmit) {
        guard let taken = takeSubmittedDraft() else { return }
        switch mode {
        case .send:
            onSend(taken.text, taken.images, taken.files)
        case .followUp:
            if let onFollowUp {
                onFollowUp(taken.text, taken.images, taken.files)
            } else {
                onSend(taken.text, taken.images, taken.files)
            }
        }
    }

    private func takeSubmittedDraft() -> (text: String, images: [DraftImageAttachment], files: [DraftFileAttachment])? {
        guard ComposerSendPolicy.canSend(
            text: text,
            attachmentCount: totalAttachmentCount,
            isBusy: isBusy
        ) else { return nil }
        let images = attachments
        let files = fileAttachments
        let payload = text.trimmingCharacters(in: .whitespacesAndNewlines)
        #if os(iOS)
        // Clear through the active native input transaction while retaining
        // the field and its keyboard, including confirmed IME composition.
        NativeComposerEditing.clearSubmittedText(text)
        #endif
        text = ""
        attachments = []
        fileAttachments = []
        attachmentError = nil
        recall.reset()
        requestFocus()
        return (payload, images, files)
    }

    private func recallQueuedIfEmpty() -> Bool {
        guard text.isEmpty && attachments.isEmpty && fileAttachments.isEmpty else { return false }
        return onRecallQueued?() ?? false
    }

    /// Up / Down step through this session's prompts when the caret sits on the
    /// edge line; otherwise the key keeps moving the caret inside the text.
    /// Attachments are untouched and nothing is sent.
    private func recallHistory(older: Bool) -> KeyPress.Result {
        guard caretAllowsRecall(older: older) else { return .ignored }
        let next = older
            ? recall.older(entries: history, current: text)
            : recall.newer(entries: history)
        guard let next else { return .ignored }
        #if os(macOS)
        if let editor = activeEditor {
            // Native replacement updates the text binding and places the caret
            // after the recalled prompt without a persistent selection binding.
            editor.insertText(next, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        } else {
            text = next
        }
        #else
        text = next
        #endif
        return .handled
    }

    private func caretAllowsRecall(older: Bool) -> Bool {
        if !older, !recall.isBrowsing { return false }
        // An untouched recalled entry keeps stepping, even across its own lines.
        if recall.isShowingUnchanged(text) { return true }
        #if os(macOS)
        if let editor = (NSApp.keyWindow ?? NSApp.orderedWindows.first)?.firstResponder as? NSTextView {
            // Leave arrows to an input method choosing a candidate.
            guard !editor.hasMarkedText() else { return false }
            return editor.caretIsOnEdgeLine(first: older)
        }
        #endif
        // No caret access here (iOS 17): only an empty field starts browsing.
        return text.isEmpty
    }

    #if os(macOS)
    private var activeEditor: NSTextView? {
        guard let editor = (NSApp.keyWindow ?? NSApp.orderedWindows.first)?.firstResponder as? NSTextView,
              editor.isEditable else { return nil }
        return editor
    }

    private func insertLineBreak() {
        guard let editor = activeEditor, !editor.hasMarkedText() else { return }
        editor.insertText("\n", replacementRange: editor.selectedRange())
    }

    #if DEBUG
    private static var didReplayInspectionKeys = false

    /// Debug-only acceptance without driving the keyboard: with
    /// `CORRAL_INSPECT_COMPOSER_KEYS` (`draft:<text>`, `up`, `down`, comma
    /// separated, one step every three seconds) real arrow key events go
    /// through the window to the selected pane's field. Release has none.
    private func replayInspectionKeys() async {
        guard let script = ProcessInfo.processInfo.environment["CORRAL_INSPECT_COMPOSER_KEYS"] else { return }
        try? await Task.sleep(for: .seconds(3))
        // The selected pane's composer (the one not stepping back) takes it, once.
        guard !Task.isCancelled, !recedes, !Self.didReplayInspectionKeys else { return }
        Self.didReplayInspectionKeys = true
        requestFocus()
        for step in script.split(separator: ",").map(String.init) {
            try? await Task.sleep(for: .seconds(3))
            if step.hasPrefix("draft:") {
                text = String(step.dropFirst(6)).replacingOccurrences(of: "\\n", with: "\n")
                if let editor = activeEditor {
                    editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
                }
                continue
            }
            let up = step == "up"
            guard let window = NSApp.keyWindow ?? NSApp.orderedWindows.first,
                  let key = UnicodeScalar(up ? NSUpArrowFunctionKey : NSDownArrowFunctionKey),
                  let event = NSEvent.keyEvent(
                      with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                      context: nil, characters: String(key), charactersIgnoringModifiers: String(key),
                      isARepeat: false, keyCode: up ? 126 : 125
                  ) else { continue }
            window.sendEvent(event)
        }
    }
    #endif
    #endif

    private func addAttachments(from providers: [NSItemProvider]) {
        for provider in providers.prefix(max(0, Self.maxAttachments - totalAttachmentCount)) {
            guard canAttachMore else { break }
            switch ComposerAttachmentSource(provider: provider) {
            case .fileURL:
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, url.isFileURL else { return }
                    Task { @MainActor in addFileURLs([url]) }
                }
            case .image:
                _ = provider.loadDataRepresentation(for: .image) { data, _ in
                    guard let data else { return }
                    Task { @MainActor in addImageData([data]) }
                }
            case .file(let type):
                let suggestedName = provider.suggestedName
                let maxFileBytes = ComposerSendPolicy.maxFileAttachmentBytes
                _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                    guard let url else { return }
                    let name = suggestedName.flatMap { ($0 as NSString).pathExtension.isEmpty ? nil : $0 }
                        ?? url.lastPathComponent
                    // The system may remove a provider's temporary file as soon as this callback returns.
                    let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                    guard let size else { return }
                    if size > maxFileBytes {
                        Task { @MainActor in attachmentError = String(localized: "composer.file_too_large") }
                        return
                    }
                    guard let data = try? Data(contentsOf: url), !data.isEmpty else { return }
                    Task { @MainActor in ingestLoadedFile(name: name, data: data, isExplicitImage: false) }
                }
            case nil:
                continue
            }
        }
    }

    private func addFileURLs(_ urls: [URL]) {
        attachmentError = nil
        for url in urls {
            guard canAttachMore else { break }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if values?.isDirectory == true {
                attachmentError = String(localized: "composer.folder_unsupported")
                continue
            }
            if let fileSize = values?.fileSize, fileSize > ComposerSendPolicy.maxFileAttachmentBytes {
                attachmentError = String(localized: "composer.file_too_large")
                continue
            }
            guard let data = try? Data(contentsOf: url), !data.isEmpty else { continue }
            let isImageType = Self.standardRasterExtensions.contains(url.pathExtension.lowercased())
            ingestLoadedFile(name: url.lastPathComponent, data: data, isExplicitImage: isImageType)
        }
    }

    private func ingestLoadedFile(name: String, data: Data, isExplicitImage: Bool) {
        guard canAttachMore else { return }
        if data.count > ComposerSendPolicy.maxFileAttachmentBytes {
            attachmentError = String(localized: "composer.file_too_large")
            return
        }
        if isExplicitImage, data.count <= Self.maxImageBytes,
           let encoded = ImageAttachmentEncoder.encode(data) {
            attachmentError = nil
            attachments.append(DraftImageAttachment(id: UUID(), base64: encoded.base64, preview: encoded.preview))
            return
        }
        attachmentError = nil
        let cleanName = ChatFileLink.sanitizedFileName(name, fallback: "attachment")
        fileAttachments.append(DraftFileAttachment(id: UUID(), name: cleanName, data: data))
    }

    private func addImageData(_ items: [Data]) {
        attachmentError = nil
        for data in items {
            guard canAttachMore,
                  let encoded = ImageAttachmentEncoder.encode(data) else { continue }
            attachments.append(DraftImageAttachment(id: UUID(), base64: encoded.base64, preview: encoded.preview))
        }
    }
}

/// A provider can advertise multiple representations of the same clipboard item.
/// Prefer a real file URL to its thumbnail, and leave text and web links to the editor.
enum ComposerAttachmentSource {
    case fileURL, image, file(UTType)

    init?(provider: NSItemProvider) {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        if types.contains(where: { $0.conforms(to: .fileURL) }) {
            self = .fileURL
            return
        }
        let hasText = types.contains(where: { $0.conforms(to: .plainText) })
        let hasRichText = Self.hasRichText(provider)
        if types.contains(where: { $0.conforms(to: .image) }), !(hasText && hasRichText) {
            self = .image
            return
        }
        guard !types.contains(where: { $0.conforms(to: .url) }) else { return nil }
        if let name = provider.suggestedName, let declaredType = UTType(filenameExtension: (name as NSString).pathExtension),
           let representation = types.first(where: { $0.conforms(to: declaredType) && $0.conforms(to: .data) }) {
            self = .file(representation)
        } else if !hasText, !hasRichText,
                  let type = types.first(where: { $0.conforms(to: .data) && !$0.conforms(to: .text) }) {
            self = .file(type)
        } else {
            return nil
        }
    }

    static func hasRichText(_ provider: NSItemProvider) -> Bool {
        [UTType.rtf, .rtfd, .html].contains { provider.hasItemConformingToTypeIdentifier($0.identifier) }
    }
}

#if os(iOS)
@MainActor
private final class DraftPreviewCleanupBox {
    var urls: [URL] = []

    func cleanUp() {
        for url in urls {
            DraftImagePreview.remove(url)
        }
        urls.removeAll()
    }
}
#endif

#if os(macOS)
private extension NSTextView {
    /// Caret (no selection) on the first or last visual line, wrapping included.
    func caretIsOnEdgeLine(first: Bool) -> Bool {
        let range = selectedRange()
        guard range.length == 0 else { return false }
        let edge = first ? 0 : (string as NSString).length
        guard range.location != edge else { return true }
        let caret = firstRect(forCharacterRange: NSRange(location: range.location, length: 0), actualRange: nil)
        let edgeLine = firstRect(forCharacterRange: NSRange(location: edge, length: 0), actualRange: nil)
        return abs(caret.midY - edgeLine.midY) < 1
    }
}
#endif

extension EnvironmentValues {
    /// Set by a Mac split pane whose neighbour has focus; the iPhone never sets it.
    @Entry var composerRecedes = false
}

/// Expand the control to a 44-point hit target without changing layout height.
private struct ComposerHitTarget: ViewModifier {
    @Environment(\.interfaceScale) private var interfaceScale
    var visual: CGFloat

    func body(content: Content) -> some View {
        let slop = max(0, (TouchTarget.minimum - visual) / 2)
        content
            .interfacePadding(slop)
            .contentShape(Rectangle())
            .interfacePadding(-slop)
    }
}

/// One native material surface; nested controls do not stack extra glass layers.
private struct ComposerMaterial: ViewModifier {
    @Environment(\.interfaceScale) private var interfaceScale
    let shape: RoundedRectangle
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        let stroked = Group {
            if reduceTransparency {
                content.background(Palette.elevatedCanvas, in: shape)
            } else if #available(iOS 26.0, *) {
                content.glassEffect(.regular, in: shape)
            } else {
                content.background(.regularMaterial, in: shape)
            }
        }
        stroked.overlay {
            shape.strokeBorder(
                Palette.inkPrimary.opacity(colorScheme == .dark ? 0.11 : 0.08),
                lineWidth: 0.5
            )
        }
    }
}

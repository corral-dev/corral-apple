#if os(macOS)
import AppKit
import SwiftUI

extension MacConversationTable {
    final class MacMessageRowCell: NSView {
        static let identifier = NSUserInterfaceItemIdentifier("MacNativeMessageRow")

        private let separatorLabel: NSTextField = {
            let field = NSTextField(labelWithString: "")
            field.alignment = .center
            field.textColor = NSColor(Palette.inkSecondary)
            field.lineBreakMode = .byTruncatingTail
            field.isSelectable = false
            field.drawsBackground = false
            field.isHidden = true
            return field
        }()
        private final class CopyActionButton: NSButton {
            var usesOverlayPill = false {
                didSet {
                    if oldValue != usesOverlayPill { updatePillLayer() }
                }
            }

            override init(frame frameRect: NSRect) {
                super.init(frame: frameRect)
                wantsLayer = true
            }

            @available(*, unavailable)
            required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

            override func hitTest(_ point: NSPoint) -> NSView? {
                guard isEnabled, !isHidden, alphaValue > 0.01 else { return nil }
                return super.hitTest(point)
            }

            private static let pillFill = NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return isDark
                    ? NSColor(srgbRed: 0.165, green: 0.180, blue: 0.212, alpha: 0.94)
                    : NSColor(srgbRed: 0.953, green: 0.965, blue: 0.961, alpha: 0.94)
            }

            private static let pillBorder = NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return isDark
                    ? NSColor(srgbRed: 0.882, green: 0.894, blue: 0.918, alpha: 0.16)
                    : NSColor(srgbRed: 0.086, green: 0.125, blue: 0.110, alpha: 0.12)
            }

            override func layout() {
                super.layout()
                updatePillLayer()
            }

            override func viewDidChangeEffectiveAppearance() {
                super.viewDidChangeEffectiveAppearance()
                updatePillLayer()
            }

            private func updatePillLayer() {
                guard let layer else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                if usesOverlayPill, bounds.width > 1, bounds.height > 1 {
                    let radius = min(bounds.width, bounds.height) * 0.5
                    layer.cornerRadius = radius
                    layer.cornerCurve = .continuous
                    layer.borderWidth = 0.5
                    effectiveAppearance.performAsCurrentDrawingAppearance {
                        layer.backgroundColor = Self.pillFill.cgColor
                        layer.borderColor = Self.pillBorder.cgColor
                    }
                } else {
                    layer.backgroundColor = nil
                    layer.borderWidth = 0
                    layer.borderColor = nil
                }
                CATransaction.commit()
            }
        }

        private let bubbleBackdrop = BubbleBackdropView()
        private let textMount = MacMessageTextMount()
        private let copyButton: CopyActionButton = {
            let button = CopyActionButton()
            button.isBordered = false
            button.bezelStyle = .inline
            button.imagePosition = .imageOnly
            button.contentTintColor = NSColor(Palette.inkSecondary)
            button.focusRingType = .none
            button.alphaValue = 0
            button.isEnabled = false
            return button
        }()

        private var descriptor: MacNativeMessageDescriptor?
        private var isFirst = false
        private var interfaceScale: CGFloat = 1
        private var sessionTextScale: CGFloat = 1
        private var colorScheme: ColorScheme = .light
        private weak var document: MacConversationTextDocument?
        private(set) var rowID: String?
        var onDidCopy: ((MacMessageRowCell) -> Void)?
        var geometryLookup: ((String, CGFloat, MacNativeMessageDescriptor, Bool, CGFloat, CGFloat, MacConversationTextDocument) -> NativeMessageGeometry?)?
        private var hovering = false
        private var copied = false
        private var copiedResetTask: Task<Void, Never>?
        private var lastPreparedKey: String?
        private var lastCopyAppearanceKey: (Bool, UInt64, String)?
        private struct GeometryCacheKey: Equatable {
            let effectiveRowWidth: CGFloat
            let descriptor: MacNativeMessageDescriptor
            let isFirst: Bool
            let interfaceScale: CGFloat
            let sessionTextScale: CGFloat
            let colorScheme: ColorScheme
            let documentID: ObjectIdentifier
            let textIdentity: ObjectIdentifier?
        }
        private var cachedGeometry: (key: GeometryCacheKey, value: NativeMessageGeometry)?

        private struct CopySymbolKey: Hashable {
            let copied: Bool
            let pointSizeBits: UInt64
        }
        private static var copySymbolCache: [CopySymbolKey: NSImage] = [:]
        private static var copyLocalizedCache: (localeID: String, copied: String, copyMarkdown: String)?
        private static let userLinkAttributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: NSColor(Palette.userBubbleForeground),
            .underlineStyle: 0,
            .cursor: NSCursor.pointingHand,
        ]
        private static let assistantLinkAttributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: NSColor(Palette.accent),
            .underlineStyle: 0,
            .cursor: NSCursor.pointingHand,
        ]
        private static let defaultSelectedTextAttributes: [NSAttributedString.Key: Any] = [
            .backgroundColor: NSColor.selectedTextBackgroundColor,
        ]

        override init(frame: NSRect) {
            super.init(frame: frame)
            identifier = Self.identifier
            wantsLayer = true
            layerContentsRedrawPolicy = .never
            bubbleBackdrop.isHidden = true
            addSubview(separatorLabel)
            addSubview(bubbleBackdrop)
            addSubview(textMount)
            copyButton.target = self
            copyButton.action = #selector(copyClicked)
            addSubview(copyButton)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override var isFlipped: Bool { true }

        override func menu(for event: NSEvent) -> NSMenu? { paneSessionContextMenu() }

        override func scrollWheel(with event: NSEvent) {
            if let scroll = enclosingScrollView {
                scroll.scrollWheel(with: event)
            } else {
                super.scrollWheel(with: event)
            }
        }

        override func prepareForReuse() {
            super.prepareForReuse()
            textMount.onNeedsAttachment = nil
            textMount.releaseTextView()
            geometryLookup = nil
            rowID = nil
            descriptor = nil
            document = nil
            lastPreparedKey = nil
            hovering = false
            copied = false
            copiedResetTask?.cancel()
            copiedResetTask = nil
            cachedGeometry = nil
            copyButton.layer?.removeAllAnimations()
            copyButton.alphaValue = 0
            copyButton.isEnabled = false
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            ensureTextViewAttached()
        }

        override func viewDidUnhide() {
            super.viewDidUnhide()
            ensureTextViewAttached()
        }

        /// Self-heals a live native message cell if its shared `NSTextView` was
        /// detached by another mount or replaced by a document update.
        func ensureTextViewAttached() {
            guard window != nil, !isHiddenOrHasHiddenAncestor,
                  let descriptor, let document,
                  let textView = document.textView(for: descriptor.seq) else { return }
            if textMount.textView !== textView || textView.superview !== textMount {
                configureTextView(textView, isUser: descriptor.isUser)
                textMount.attach(textView)
                needsLayout = true
            } else if textView.isHidden {
                textView.isHidden = false
                textView.needsDisplay = true
            }
        }

        func matchesNativeBinding(seq: Int, document: MacConversationTextDocument) -> Bool {
            descriptor?.seq == seq
                && self.document === document
                && textMount.textView != nil
                && textMount.textView === document.textView(for: seq)
                && textMount.textView?.superview === textMount
        }

        func configure(
            rowID: String,
            descriptor: MacNativeMessageDescriptor,
            isFirst: Bool,
            isHovered: Bool,
            interfaceScale: CGFloat,
            sessionTextScale: CGFloat,
            colorScheme: ColorScheme,
            document: MacConversationTextDocument,
            mediaAvailable: Bool,
            mediaGeneration: Int,
            onPrepareMedia: ((Int, String) -> Void)?
        ) {
            let previousSeq = self.descriptor?.seq
            self.rowID = rowID
            self.descriptor = descriptor
            self.isFirst = isFirst
            self.interfaceScale = interfaceScale
            self.sessionTextScale = sessionTextScale
            self.colorScheme = colorScheme
            self.document = document

            if previousSeq != descriptor.seq {
                copied = false
                copiedResetTask?.cancel()
                copiedResetTask = nil
                cachedGeometry = nil
            }
            hovering = isHovered

            if let label = descriptor.separatorLabel {
                if separatorLabel.stringValue != label { separatorLabel.stringValue = label }
                separatorLabel.setAccessibilityLabel(descriptor.separatorAccessibilityLabel ?? label)
                separatorLabel.setAccessibilityIdentifier("chat.time-separator")
                separatorLabel.isHidden = false
            } else {
                separatorLabel.isHidden = true
            }

            textMount.onNeedsAttachment = { [weak self] in
                guard let self, let descriptor = self.descriptor, let document = self.document,
                      let tv = document.textView(for: descriptor.seq) else { return nil }
                self.configureTextView(tv, isUser: descriptor.isUser)
                return tv
            }
            if let textView = document.textView(for: descriptor.seq) {
                configureTextView(textView, isUser: descriptor.isUser)
                textMount.attach(textView)
            }

            if !descriptor.isStreaming, let source = descriptor.copySource, !source.isEmpty, let onPrepareMedia {
                let key = "\(descriptor.seq)|\(colorScheme)|\(mediaAvailable)|\(mediaGeneration)|\(source.count)|\(source.hashValue)"
                if lastPreparedKey != key {
                    lastPreparedKey = key
                    onPrepareMedia(descriptor.seq, source)
                }
            }

            updateCopyAppearance()
            updateCopyVisibility(animated: false)
            needsLayout = true
        }

        private func configureTextView(_ textView: NSTextView, isUser: Bool) {
            if let direct = textView as? MacDirectMessageTextView,
               direct.configuredStaticAttributesForUser == isUser {
                return
            }
            if textView.isEditable { textView.isEditable = false }
            if !textView.isSelectable { textView.isSelectable = true }
            if textView.drawsBackground { textView.drawsBackground = false }
            if !textView.isRichText { textView.isRichText = true }
            if textView.textContainerInset != .zero { textView.textContainerInset = .zero }
            if textView.isVerticallyResizable { textView.isVerticallyResizable = false }
            if textView.isHorizontallyResizable { textView.isHorizontallyResizable = false }
            let maximumSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            if textView.maxSize != maximumSize { textView.maxSize = maximumSize }
            if textView.autoresizingMask != [] { textView.autoresizingMask = [] }
            if textView.focusRingType != .none { textView.focusRingType = .none }
            // Disable AppKit background text-checking operations on read-only
            // chat bubbles (Markdown and path links are already baked in).
            if textView.isAutomaticLinkDetectionEnabled { textView.isAutomaticLinkDetectionEnabled = false }
            if textView.isAutomaticDataDetectionEnabled { textView.isAutomaticDataDetectionEnabled = false }
            if textView.isAutomaticTextCompletionEnabled { textView.isAutomaticTextCompletionEnabled = false }
            if textView.isContinuousSpellCheckingEnabled { textView.isContinuousSpellCheckingEnabled = false }
            if textView.isGrammarCheckingEnabled { textView.isGrammarCheckingEnabled = false }
            if textView.isAutomaticSpellingCorrectionEnabled { textView.isAutomaticSpellingCorrectionEnabled = false }
            if textView.isAutomaticQuoteSubstitutionEnabled { textView.isAutomaticQuoteSubstitutionEnabled = false }
            if textView.isAutomaticDashSubstitutionEnabled { textView.isAutomaticDashSubstitutionEnabled = false }
            if textView.isAutomaticTextReplacementEnabled { textView.isAutomaticTextReplacementEnabled = false }
            if textView.isIncrementalSearchingEnabled { textView.isIncrementalSearchingEnabled = false }

            textView.linkTextAttributes = isUser ? Self.userLinkAttributes : Self.assistantLinkAttributes
            textView.selectedTextAttributes = Self.defaultSelectedTextAttributes
            if let direct = textView as? MacDirectMessageTextView {
                direct.configuredStaticAttributesForUser = isUser
            }
        }

        private func resolvedGeometry() -> NativeMessageGeometry? {
            guard let descriptor, let document, bounds.width > 1 else { return nil }
            let effW = NativeMessageGeometry.effectiveRowWidth(for: bounds.width, interfaceScale: interfaceScale)
            let geoKey = GeometryCacheKey(
                effectiveRowWidth: effW,
                descriptor: descriptor,
                isFirst: isFirst,
                interfaceScale: interfaceScale,
                sessionTextScale: sessionTextScale,
                colorScheme: colorScheme,
                documentID: ObjectIdentifier(document),
                textIdentity: document.text(for: descriptor.seq).map(ObjectIdentifier.init)
            )
            if let cached = cachedGeometry, cached.key == geoKey {
                return cached.value.translated(forCellWidth: bounds.width)
            }
            if let rowID, let shared = geometryLookup?(rowID, bounds.width, descriptor, isFirst, interfaceScale, sessionTextScale, document) {
                cachedGeometry = (geoKey, shared)
                return shared
            }
            let computed = NativeMessageGeometry.compute(
                cellWidth: bounds.width,
                descriptor: descriptor,
                isFirst: isFirst,
                interfaceScale: interfaceScale,
                sessionTextScale: sessionTextScale,
                document: document,
                commitContainerWidth: true
            )
            cachedGeometry = (geoKey, computed)
            return computed
        }

        func containsHoverPoint(_ point: NSPoint) -> Bool {
            guard let geometry = resolvedGeometry(), !geometry.copyFrame.isEmpty else { return false }
            let pad = Space.sm * max(interfaceScale, 0.5)
            let band = geometry.bubbleFrame.union(geometry.copyFrame).insetBy(dx: -pad, dy: -2)
            return band.contains(point)
        }

        func setHovered(_ isHovered: Bool, animated: Bool) {
            guard hovering != isHovered else { return }
            hovering = isHovered
            updateCopyVisibility(animated: animated)
        }

        func forceUnhoverIfNeeded() {
            guard hovering else { return }
            hovering = false
            updateCopyVisibility(animated: false)
        }

        func resetCopied() {
            guard copied else { return }
            copied = false
            copiedResetTask?.cancel()
            copiedResetTask = nil
            updateCopyAppearance()
            updateCopyVisibility(animated: false)
        }

        #if DEBUG
        var isCopyVisibleForTesting: Bool {
            !copyButton.isHidden && copyButton.alphaValue > 0.001
        }
        var isHoveredForTesting: Bool { hovering }
        var isCopiedForTesting: Bool { copied }
        var copyUsesOverlayPillForTesting: Bool { copyButton.usesOverlayPill }
        var copyFrameForTesting: NSRect { copyButton.frame }
        var textFrameForTesting: NSRect { textMount.frame }
        func hitTestCopyButtonForTesting(cellPoint: NSPoint) -> NSView? {
            copyButton.hitTest(cellPoint)
        }
        var hoverBandForTesting: NSRect? {
            guard let geometry = resolvedGeometry(), !geometry.copyFrame.isEmpty else { return nil }
            let pad = Space.sm * max(interfaceScale, 0.5)
            return geometry.bubbleFrame.union(geometry.copyFrame).insetBy(dx: -pad, dy: -2)
        }
        #endif

        override func layout() {
            super.layout()
            guard let descriptor, let geometry = resolvedGeometry() else { return }
            ensureTextViewAttached()
            if !separatorLabel.isHidden {
                if separatorLabel.font != geometry.separatorFont {
                    separatorLabel.font = geometry.separatorFont
                }
                if separatorLabel.frame != geometry.separatorFrame {
                    separatorLabel.frame = geometry.separatorFrame
                }
            }
            bubbleBackdrop.isHidden = !geometry.hasBubble
            if geometry.hasBubble {
                let targetFill = descriptor.isUser ? NSColor(Palette.userBubble) : NSColor(Palette.assistantBubble)
                if bubbleBackdrop.fillColor != targetFill { bubbleBackdrop.fillColor = targetFill }
                if bubbleBackdrop.cornerRadius != geometry.cornerRadius { bubbleBackdrop.cornerRadius = geometry.cornerRadius }
                if bubbleBackdrop.tailRadius != geometry.tailRadius { bubbleBackdrop.tailRadius = geometry.tailRadius }
                if bubbleBackdrop.frame != geometry.bubbleFrame {
                    bubbleBackdrop.frame = geometry.bubbleFrame
                }
            }
            if textMount.frame != geometry.textFrame {
                textMount.frame = geometry.textFrame
            }
            textMount.layoutSubtreeIfNeeded()

            let hasCopy = !geometry.copyFrame.isEmpty
            copyButton.isHidden = !hasCopy
            copyButton.usesOverlayPill = geometry.copyUsesOverlayPill
            if hasCopy, copyButton.frame != geometry.copyFrame {
                copyButton.frame = geometry.copyFrame
            }
        }

        @objc private func copyClicked() {
            guard let source = descriptor?.copySource, !source.allSatisfy(\.isWhitespace) else { return }
            PlatformPasteboard.copy(source)
            onDidCopy?(self)
            copied = true
            updateCopyAppearance()
            updateCopyVisibility(animated: true)
            let announcement = String(localized: "chat.copied")
            NSAccessibility.post(
                element: NSApp as Any,
                notification: .announcementRequested,
                userInfo: [.announcement: announcement]
            )
            copiedResetTask?.cancel()
            copiedResetTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled, let self else { return }
                self.copied = false
                self.updateCopyAppearance()
                self.updateCopyVisibility(animated: true)
            }
        }

        private func updateCopyAppearance() {
            let pointSize = 11 * max(interfaceScale, 0.5)
            let localeID = Locale.current.identifier
            let key = (copied, Double(pointSize).bitPattern, localeID)
            if let last = lastCopyAppearanceKey, last.0 == key.0, last.1 == key.1, last.2 == key.2 {
                return
            }
            lastCopyAppearanceKey = key

            let symKey = CopySymbolKey(copied: copied, pointSizeBits: key.1)
            if let cachedImage = Self.copySymbolCache[symKey] {
                copyButton.image = cachedImage
            } else {
                let symbolName = copied ? "checkmark" : "doc.on.doc"
                let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
                let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                    .withSymbolConfiguration(config)
                if let image {
                    Self.copySymbolCache[symKey] = image
                }
                copyButton.image = image
            }

            let strings: (copied: String, copyMarkdown: String)
            if let cached = Self.copyLocalizedCache, cached.localeID == localeID {
                strings = (cached.copied, cached.copyMarkdown)
            } else {
                let resolved = (
                    copied: String(localized: "chat.copied"),
                    copyMarkdown: String(localized: "chat.copy_markdown")
                )
                Self.copyLocalizedCache = (localeID, resolved.copied, resolved.copyMarkdown)
                strings = resolved
            }
            copyButton.toolTip = copied ? strings.copied : strings.copyMarkdown
            copyButton.setAccessibilityLabel(strings.copyMarkdown)
        }

        private func updateCopyVisibility(animated: Bool) {
            let hasCopy = descriptor?.copySource.map { !$0.allSatisfy(\.isWhitespace) } ?? false
            let visible = hasCopy && (hovering || copied || (descriptor?.copyAlwaysVisible == true))
            let targetAlpha: CGFloat = visible ? 1 : 0
            if copyButton.isEnabled != visible {
                copyButton.isEnabled = visible
            }
            if animated && visible {
                guard copyButton.alphaValue != targetAlpha else { return }
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.12
                    copyButton.animator().alphaValue = targetAlpha
                }
            } else {
                copyButton.layer?.removeAllAnimations()
                if copyButton.alphaValue != targetAlpha {
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0
                        ctx.allowsImplicitAnimation = false
                        copyButton.animator().alphaValue = targetAlpha
                        copyButton.alphaValue = targetAlpha
                    }
                }
            }
        }
    }

    /// Reusable cell: a SwiftUI host that fills the row the table assigns.
    final class RowCell: NSView {
        static let identifier = NSUserInterfaceItemIdentifier("MacConversationRow")
        private let hosting = RowHostingView(rootView: AnyView(EmptyView()))
        private(set) var rowID: String?

        override init(frame: NSRect) {
            super.init(frame: frame)
            identifier = Self.identifier
            hosting.sizingOptions = []
            hosting.translatesAutoresizingMaskIntoConstraints = true
            hosting.autoresizingMask = [.width, .height]
            hosting.frame = bounds
            addSubview(hosting)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override var isFlipped: Bool { true }

        #if DEBUG
        override func layout() {
            let start = DispatchTime.now().uptimeNanoseconds
            super.layout()
            Coordinator.w1NoteCellLayout((Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000))
        }
        #endif

        override func prepareForReuse() {
            super.prepareForReuse()
            rowID = nil
            releaseTextMounts()
            // Drop stale SwiftUI subscriptions/tasks while keeping the hosting
            // view alive in `Coordinator.cells` for macOS 27 hover hit-testing.
            hosting.rootView = AnyView(EmptyView())
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            healTextMounts()
        }

        override func viewDidUnhide() {
            super.viewDidUnhide()
            healTextMounts()
        }

        func show(_ root: AnyView, id: String) {
            rowID = id
            hosting.rootView = root
            healTextMounts()
        }

        func releaseTextMounts() {
            func visit(_ view: NSView) {
                if let mount = view as? MacMessageTextMount {
                    mount.releaseTextView()
                    return
                }
                for subview in view.subviews { visit(subview) }
            }
            visit(hosting)
        }

        func healTextMounts() {
            guard window != nil, !isHiddenOrHasHiddenAncestor else { return }
            func visit(_ view: NSView) {
                if let mount = view as? MacMessageTextMount {
                    mount.healAttachmentIfNeeded()
                    return
                }
                for subview in view.subviews { visit(subview) }
            }
            visit(hosting)
        }
    }

    /// Rows contain no scrollable SwiftUI content: wheel and trackpad
    /// scrolling over a row always belongs to the conversation.
    final class RowHostingView: NSHostingView<AnyView> {
        override func menu(for event: NSEvent) -> NSMenu? {
            if let menu = super.menu(for: event), !menu.items.isEmpty {
                return menu
            }
            return paneSessionContextMenu()
        }

        #if DEBUG
        override func layout() {
            let start = DispatchTime.now().uptimeNanoseconds
            super.layout()
            Coordinator.w1NoteRowLayout((Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000))
        }
        #endif

        override func scrollWheel(with event: NSEvent) {
            if let scroll = enclosingScrollView {
                scroll.scrollWheel(with: event)
            } else {
                super.scrollWheel(with: event)
            }
        }
    }

}

#endif

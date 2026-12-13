#if os(macOS)
import AppKit
import SwiftUI

/// What one conversation row renders. Equality decides whether a row is
/// rendered and measured again.
enum MacConversationRowValue: Equatable {
    case loadError(String)
    case earlierHistory(isLoading: Bool)
    case timeline(ConversationTimelineItem, separator: Date?, gap: CGFloat)
    case prompts(ChatPromptsCardState)
    case activity(ChatActivityState)
}

/// Lightweight value descriptor enabling pure-AppKit row rendering and
/// direct TextKit height calculation without SwiftUI `NSHostingView`
/// teardown/rebuild on scroll or `NSHostingController` measurement.
struct MacNativeMessageDescriptor: Equatable {
    let seq: Int
    let isUser: Bool
    let copySource: String?
    let separatorLabel: String?
    let separatorAccessibilityLabel: String?
    let gap: CGFloat
    let isStreaming: Bool
    let copyAlwaysVisible: Bool
}

/// Ids match the lazy stack's scroll targets ("message-<seq>", "tools-<seq>",
/// "prompts", "activity"), so jumps and reading anchors keep their meaning.
struct MacConversationRow: Equatable, Identifiable {
    let id: String
    let value: MacConversationRowValue
    var mediaRevision: Int = 0
    var nativeMessage: MacNativeMessageDescriptor? = nil
}

/// Inputs that change every row's rendering and size.
struct MacConversationRenderKey: Equatable {
    var interfaceScale: CGFloat
    var sessionTextScale: CGFloat
    var colorScheme: ColorScheme
    var runtimeID: String?
    var document: ObjectIdentifier?
    var imageLoader: ObjectIdentifier? = nil
    var mediaAvailable: Bool = false
    var mediaGeneration: Int = 0
}

/// Row heights measured for one conversation document. The document outlives
/// its table, so a table rebuilt when a pane returns from its terminal reuses
/// them; re-measuring every row of a long history through SwiftUI blocked the
/// window for seconds on each return (2026-10-14). Keys still include content
/// and width, so only changed rows are measured again.
@MainActor
final class MacConversationRowHeights {
    fileprivate var measured: [String: MacConversationTable.Coordinator.Measured] = [:]

    /// Drop rows that left the conversation once they clearly outnumber it.
    fileprivate func prune(keeping ids: [String: Int]) {
        guard measured.count > ids.count * 2 + 64 else { return }
        measured = measured.filter { ids[$0.key] != nil }
    }
}

/// Non-observed bridge that pushes safe-area inset updates directly into
/// `NSScrollView.contentInsets` without triggering a SwiftUI state transaction
/// during `NSHostingView.layout()`.
@MainActor
final class MacConversationInsetBridge {
    var latest = EdgeInsets()
    weak var coordinator: MacConversationTable.Coordinator?

    func update(_ insets: EdgeInsets) {
        guard latest != insets else { return }
        latest = insets
        coordinator?.applySafeAreaInsets(insets)
    }
}

/// The Mac conversation (owner decision 2026-10-13): a native table whose every
/// row height is measured from that row's own SwiftUI layout before the table
/// tiles it. A lazy stack places unrealized rows at estimated heights, which
/// left blank viewports and stale positions after switching, zoom and fast
/// scrolling. Cells are reused; the native text views inside stay owned by the
/// conversation's shared text document.
struct MacConversationTable: NSViewRepresentable {
    var rows: [MacConversationRow]
    var renderKey: MacConversationRenderKey
    var rowContent: (MacConversationRow) -> AnyView
    /// Safe-area insets the content scrolls under (pane chrome, composer).
    var insets: EdgeInsets = EdgeInsets()
    var insetBridge: MacConversationInsetBridge? = nil
    var prepSettled: Bool = false
    var documentRevision: UInt64 = 0
    var scrollToLatestRequest: Int
    @Binding var scrollToMessageID: String?
    /// Nil when no older pages exist. Returns whether older rows arrived.
    var onLoadEarlier: (() async -> Bool)?
    var onFollowChange: (Bool) -> Void
    /// Optional non-streaming media/diagram warm-up for pure-AppKit message rows.
    var onPrepareMedia: ((Int, String) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        let scroll = ConversationScrollView()
        scroll.coordinator = coordinator
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.horizontalScrollElasticity = .none
        let table = ConversationTableView()
        table.coordinator = coordinator
        table.dataSource = coordinator
        table.delegate = coordinator
        table.headerView = nil
        table.style = .fullWidth
        table.selectionHighlightStyle = .none
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.allowsTypeSelect = false
        table.refusesFirstResponder = true
        table.focusRingType = .none
        table.gridStyleMask = []
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.usesAutomaticRowHeights = false
        // AppKit includes style-dependent margins outside the column. Let its
        // native fitting API own that space so the document never overflows.
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("conversation"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        scroll.documentView = table
        coordinator.attach(scroll: scroll, table: table)
        coordinator.update(self, environment: context.environment)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(self, environment: context.environment)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    // MARK: - Native views

    final class ConversationScrollView: NSScrollView {
        weak var coordinator: Coordinator?
        private var hoverTrackingArea: NSTrackingArea?

        override func menu(for event: NSEvent) -> NSMenu? { paneSessionContextMenu() }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = hoverTrackingArea { removeTrackingArea(existing) }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            hoverTrackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            super.mouseEntered(with: event)
            coordinator?.pointerDidMove()
        }

        override func mouseMoved(with event: NSEvent) {
            super.mouseMoved(with: event)
            coordinator?.pointerDidMove()
        }

        override func mouseExited(with event: NSEvent) {
            super.mouseExited(with: event)
            coordinator?.pointerDidExit()
        }

        /// Wheel and trackpad scrolling belong to the reader. Discrete mouse
        /// wheels have no phase, so each event counts as one reading step.
        override func scrollWheel(with event: NSEvent) {
            #if DEBUG
            MacConversationTableCounters.wheelEvents &+= 1
            #endif
            coordinator?.readerScrollWillChange(phase: event.phase, momentum: event.momentumPhase)
            super.scrollWheel(with: event)
            coordinator?.readerScrollDidChange(phase: event.phase, momentum: event.momentumPhase)
        }
    }

    final class ConversationTableView: NSTableView {
        weak var coordinator: Coordinator?

        override func menu(for event: NSEvent) -> NSMenu? { paneSessionContextMenu() }

        /// Width or style changes re-measure before the rows are tiled, so a
        /// row is never drawn at a height measured for another geometry.
        override func layout() {
            coordinator?.tableWillLayout()
            #if DEBUG
            let w1Start = DispatchTime.now().uptimeNanoseconds
            #endif
            super.layout()
            #if DEBUG
            Coordinator.w1NoteLayoutPass((Double(DispatchTime.now().uptimeNanoseconds - w1Start) / 1_000_000))
            #endif
            coordinator?.tableDidLayout()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            coordinator?.tableDidMoveToWindow()
        }

        override func viewDidHide() {
            super.viewDidHide()
            coordinator?.pointerDidExit()
        }

        override func viewDidUnhide() {
            super.viewDidUnhide()
            coordinator?.tableDidUnhide()
        }
    }

    /// Single-source geometry shared by direct row measurement and pure-AppKit
    /// message cell layout so height measurement and drawing never drift.
    @MainActor
    fileprivate struct NativeMessageGeometry {
        let separatorFrame: NSRect
        let bubbleFrame: NSRect
        let textFrame: NSRect
        let copyFrame: NSRect
        let copyUsesOverlayPill: Bool
        let hasBubble: Bool
        let cornerRadius: CGFloat
        let tailRadius: CGFloat
        let separatorFont: NSFont
        let totalHeight: CGFloat

        static func compute(
            cellWidth: CGFloat,
            descriptor: MacNativeMessageDescriptor,
            isFirst: Bool,
            interfaceScale: CGFloat,
            sessionTextScale: CGFloat,
            document: MacConversationTextDocument
        ) -> Self {
            let s = max(interfaceScale, 0.5)
            let readableCap = ChatLayout.readableWidth.map { $0 * s + 2 * Space.base }
            let effectiveRowWidth = min(cellWidth, readableCap ?? cellWidth)
            let colX = floor((cellWidth - effectiveRowWidth) / 2) + Space.base
            let colW = max(1, effectiveRowWidth - 2 * Space.base)
            let topY = (isFirst ? 0 : Space.xs * s) + descriptor.gap * s

            let sepPointSize = NSFont.preferredFont(forTextStyle: .subheadline).pointSize * s
            let sepFont = NSFont.systemFont(ofSize: sepPointSize)
            let sepFrame: NSRect
            let contentTop: CGFloat
            if descriptor.separatorLabel != nil {
                let sepLineH = ceil(sepFont.ascender - sepFont.descender + sepFont.leading)
                let sepPadV = Space.sm * s
                sepFrame = NSRect(x: colX, y: topY + sepPadV, width: colW, height: sepLineH)
                contentTop = topY + ceil(sepLineH + 2 * sepPadV)
            } else {
                sepFrame = .zero
                contentTop = topY
            }

            let hasCopy = descriptor.copySource.map { !$0.allSatisfy(\.isWhitespace) } ?? false
            let copySize = TouchTarget.iconVisual * s
            let copyGap = Space.sm * s
            // User bubbles keep their open-left copy slot inside their existing Space.xxl
            // leading indent; assistant messages reclaim the full right-hand gutter.
            let copyReserved = (descriptor.isUser && hasCopy) ? (copySize + copyGap) : 0

            let hasBubble = descriptor.isUser || ChatLayout.assistantUsesBubble
            let hPad = hasBubble ? Space.base * s : 0
            let vPad = hasBubble ? (Space.md * s) : (Space.xs * s)
            let userLead = descriptor.isUser
                ? (hasCopy ? max(0, Space.xxl - TouchTarget.iconVisual - Space.sm) : Space.xxl) * s
                : 0
            let maxTextW = max(1, colW - userLead - copyReserved - 2 * hPad)

            let bodyFont = Typography.sessionUIFont(.bubbleBody, scale: sessionTextScale * s)
            let fallbackH = ceil(bodyFont.ascender - bodyFont.descender + bodyFont.leading)
            let textSize = document.size(
                for: descriptor.seq,
                proposalWidth: maxTextW,
                font: bodyFont,
                hugWidth: descriptor.isUser
            ) ?? CGSize(width: maxTextW, height: fallbackH)

            let bubbleFrame: NSRect
            let textFrame: NSRect
            let copyFrame: NSRect
            let copyUsesOverlayPill: Bool
            if descriptor.isUser {
                let textW = min(maxTextW, textSize.width)
                let bubbleW = textW + 2 * hPad
                let bubbleH = textSize.height + 2 * vPad
                let bubbleX = colX + colW - bubbleW
                bubbleFrame = NSRect(x: bubbleX, y: contentTop, width: bubbleW, height: bubbleH)
                textFrame = NSRect(x: bubbleX + hPad, y: contentTop + vPad, width: textW, height: textSize.height)
                copyFrame = hasCopy
                    ? NSRect(x: bubbleX - copyGap - copySize, y: bubbleFrame.maxY - copySize, width: copySize, height: copySize)
                    : .zero
                copyUsesOverlayPill = false
            } else {
                let textW = maxTextW
                let bubbleW = textW + 2 * hPad
                let bubbleH = textSize.height + 2 * vPad
                let bubbleX = colX
                bubbleFrame = NSRect(x: bubbleX, y: contentTop, width: bubbleW, height: bubbleH)
                textFrame = NSRect(x: bubbleX + hPad, y: contentTop + vPad, width: textW, height: textSize.height)
                if hasCopy {
                    let inlineGap: CGFloat = 2 * s
                    let anchor = document.trailingCopyAnchor(
                        for: descriptor.seq,
                        proposalWidth: maxTextW,
                        font: bodyFont,
                        hugWidth: false
                    )
                    if let anchor, !anchor.forcesCornerOverlay,
                       ceil(anchor.lastLineUsedMaxX) + inlineGap + copySize <= textW + 0.5 {
                        let rawX = textFrame.minX + ceil(anchor.lastLineUsedMaxX) + inlineGap
                        let rawY = textFrame.minY + anchor.lastLineMidY - copySize * 0.5
                        let clampedY = min(
                            max(rawY, bubbleFrame.minY),
                            max(bubbleFrame.minY, bubbleFrame.maxY - copySize)
                        )
                        copyFrame = NSRect(x: round(rawX), y: round(clampedY), width: copySize, height: copySize)
                        copyUsesOverlayPill = false
                    } else {
                        let inset = ((anchor?.forcesCornerOverlay == true) ? Space.xs : 2) * s
                        let pillX = max(bubbleFrame.minX, bubbleFrame.maxX - copySize - inset)
                        let pillY = max(bubbleFrame.minY, bubbleFrame.maxY - copySize - inset)
                        copyFrame = NSRect(x: round(pillX), y: round(pillY), width: copySize, height: copySize)
                        copyUsesOverlayPill = true
                    }
                } else {
                    copyFrame = .zero
                    copyUsesOverlayPill = false
                }
            }

            return Self(
                separatorFrame: sepFrame,
                bubbleFrame: bubbleFrame,
                textFrame: textFrame,
                copyFrame: copyFrame,
                copyUsesOverlayPill: copyUsesOverlayPill,
                hasBubble: hasBubble,
                cornerRadius: Radius.bubble * s,
                tailRadius: (descriptor.isUser ? Radius.bubbleTail : Radius.bubble) * s,
                separatorFont: sepFont,
                totalHeight: ceil(max(bubbleFrame.maxY, 1))
            )
        }
    }

    /// Lightweight flipped backdrop painting the user bubble's asymmetric
    /// continuous corners without SwiftUI hosting overhead.
    private final class BubbleBackdropView: NSView {
        var fillColor: NSColor = NSColor(Palette.userBubble)
        var cornerRadius: CGFloat = Radius.bubble
        var tailRadius: CGFloat = Radius.bubbleTail

        override var isFlipped: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            guard bounds.width > 0, bounds.height > 0 else { return }
            let path = Self.asymmetricPath(in: bounds, radius: cornerRadius, bottomTrailing: tailRadius)
            fillColor.setFill()
            path.fill()
        }

        private static func asymmetricPath(in rect: NSRect, radius: CGFloat, bottomTrailing: CGFloat) -> NSBezierPath {
            let maxR = min(rect.width, rect.height) * 0.5
            let tl = min(radius, maxR)
            let tr = min(radius, maxR)
            let bl = min(radius, maxR)
            let br = min(bottomTrailing, maxR)
            let path = NSBezierPath()
            path.move(to: NSPoint(x: rect.minX + tl, y: rect.minY))
            path.line(to: NSPoint(x: rect.maxX - tr, y: rect.minY))
            path.appendArc(withCenter: NSPoint(x: rect.maxX - tr, y: rect.minY + tr),
                           radius: tr, startAngle: 270, endAngle: 360, clockwise: false)
            path.line(to: NSPoint(x: rect.maxX, y: rect.maxY - br))
            path.appendArc(withCenter: NSPoint(x: rect.maxX - br, y: rect.maxY - br),
                           radius: br, startAngle: 0, endAngle: 90, clockwise: false)
            path.line(to: NSPoint(x: rect.minX + bl, y: rect.maxY))
            path.appendArc(withCenter: NSPoint(x: rect.minX + bl, y: rect.maxY - bl),
                           radius: bl, startAngle: 90, endAngle: 180, clockwise: false)
            path.line(to: NSPoint(x: rect.minX, y: rect.minY + tl))
            path.appendArc(withCenter: NSPoint(x: rect.minX + tl, y: rect.minY + tl),
                           radius: tl, startAngle: 180, endAngle: 270, clockwise: false)
            path.close()
            return path
        }
    }

    /// Pure-AppKit reusable message cell: eliminates per-row `NSHostingView` +
    /// `.id(id)` SwiftUI teardown/rebuild during scrolling while preserving
    /// native multi-block selection, hover copy, time separators and media prep.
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
                    if oldValue != usesOverlayPill { needsDisplay = true }
                }
            }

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

            override func draw(_ dirtyRect: NSRect) {
                if usesOverlayPill, bounds.width > 1, bounds.height > 1 {
                    let pillRect = bounds.insetBy(dx: 0.5, dy: 0.5)
                    let radius = min(pillRect.width, pillRect.height) * 0.5
                    let path = NSBezierPath(roundedRect: pillRect, xRadius: radius, yRadius: radius)
                    Self.pillFill.setFill()
                    path.fill()
                    Self.pillBorder.setStroke()
                    path.lineWidth = 0.5
                    path.stroke()
                }
                super.draw(dirtyRect)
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
        private var hovering = false
        private var copied = false
        private var copiedResetTask: Task<Void, Never>?
        private var lastPreparedKey: String?
        private var lastCopyAppearanceKey: (Bool, UInt64, String)?
        private struct GeometryCacheKey: Equatable {
            let cellWidth: CGFloat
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
            let geoKey = GeometryCacheKey(
                cellWidth: bounds.width,
                descriptor: descriptor,
                isFirst: isFirst,
                interfaceScale: interfaceScale,
                sessionTextScale: sessionTextScale,
                colorScheme: colorScheme,
                documentID: ObjectIdentifier(document),
                textIdentity: document.text(for: descriptor.seq).map(ObjectIdentifier.init)
            )
            if let cached = cachedGeometry, cached.key == geoKey {
                return cached.value
            }
            let computed = NativeMessageGeometry.compute(
                cellWidth: bounds.width,
                descriptor: descriptor,
                isFirst: isFirst,
                interfaceScale: interfaceScale,
                sessionTextScale: sessionTextScale,
                document: document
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
                bubbleBackdrop.fillColor = descriptor.isUser ? NSColor(Palette.userBubble) : NSColor(Palette.assistantBubble)
                bubbleBackdrop.cornerRadius = geometry.cornerRadius
                bubbleBackdrop.tailRadius = geometry.tailRadius
                if bubbleBackdrop.frame != geometry.bubbleFrame {
                    bubbleBackdrop.frame = geometry.bubbleFrame
                    bubbleBackdrop.needsDisplay = true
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

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        /// Everything a row's rendering depends on besides its width.
        fileprivate struct ContentKey: Equatable {
            var value: MacConversationRowValue
            var mediaRevision: Int = 0
            var nativeMessage: MacNativeMessageDescriptor? = nil
            var nativeTextIdentity: ObjectIdentifier?
            var isFirst: Bool
            var render: MacConversationRenderKey
        }

        fileprivate struct HeightKey: Equatable {
            var content: ContentKey
            var width: CGFloat
        }

        fileprivate struct Measured {
            var key: HeightKey
            var height: CGFloat
        }

        /// A reading position: a row and its top edge relative to the viewport top.
        private struct Anchor {
            var id: String
            var offset: CGFloat
        }

        private weak var scroll: ConversationScrollView?
        private weak var table: ConversationTableView?
        private var rows: [MacConversationRow] = []
        private var indexByID: [String: Int] = [:]
        private var renderKey: MacConversationRenderKey?
        private var rowContent: ((MacConversationRow) -> AnyView)?
        private var environment = EnvironmentValues()
        private var insets = NSEdgeInsets()
        private var onLoadEarlier: (() async -> Bool)?
        private var onFollowChange: ((Bool) -> Void)?
        private var onPrepareMedia: ((Int, String) -> Void)?
        private var scrollToMessageID: Binding<String?>?
        private var lastLatestRequest: Int?

        private var heights = MacConversationRowHeights()
        private var appliedDocumentRevision: UInt64?
        private var cells: [RowCell] = []
        private let measurer = NSHostingController(rootView: AnyView(EmptyView()))
        /// Effective content width the current row heights were measured for.
        private var measuredWidth: CGFloat = 0
        /// Clip width the single column was last fitted to (`sizeLastColumnToFit`).
        /// Settling column width before the first height query avoids measuring
        /// cold rows at AppKit's 100 pt default column width.
        private var fittedClipWidth: CGFloat = 0
        private static let rowHorizontalPadding = Space.base
        private var needsRemeasure = false
        private var needsReloadRealized = false
        /// Offscreen rows still measured at an older width, drained in bounded
        /// batches once a resize stops. Measuring every row on every width step
        /// blocked the main thread for 136 ms per 4 pt at 120 messages and 479 ms
        /// at 300 (2026-11-16 probe), so a live drag remeasures only what the
        /// reader can see and the rest follows after the drag settles.
        private var reflowBacklog: [String] = []
        private var reflowTask: Task<Void, Never>?
        /// Bumped on every width change so a running sweep abandons its work.
        private var reflowGeneration = 0
        private var measuringViewport = false
        /// Rows per deferred batch; each costs one hosting measurement (~1.2 ms).
        private static let reflowBatchRows = 6

        #if DEBUG
        /// W1 first-scroll attribution: row realizations are grouped by the
        /// bounds change that revealed them. A batch closes on the next
        /// bounds change, so batch #0 is the open and batch #1 the first
        /// scroll. Prints only when CORRAL_W1_BATCH_LOG is set.
        private static let w1LogEnabled = ProcessInfo.processInfo.environment["CORRAL_W1_BATCH_LOG"] != nil
        private static var w1BatchIndex = 0
        private static var w1BatchViews = 0
        private static var w1BatchNewCells = 0
        private static var w1BatchViewMs: Double = 0
        private static var w1BatchViewMaxMs: Double = 0
        private static var w1BatchLayouts = 0
        private static var w1BatchLayoutMs: Double = 0
        private static var w1BatchMeasures = 0
        private static var w1BatchMeasureMs: Double = 0
        private static var w1BatchMakes = 0
        private static var w1BatchRowLayouts = 0
        private static var w1BatchRowLayoutMs: Double = 0
        private static var w1BatchCellLayouts = 0
        private static var w1BatchCellLayoutMs: Double = 0
        private static var w1BatchDismantles = 0
        private static var w1BatchCorrections = 0
        private static var w1PrevMakes = 0
        private static var w1PrevDismantles = 0
        private static var w1PrevCorrections = 0
        #endif

        private(set) var followsLatest = true
        private var userHasScrolled = false
        private var isReaderScrolling = false
        private var isAutoLoading = false
        private var autoLoadHeld = false
        private var historyCheckScheduled = false
        private var lastHistoryLoadRows: [MacConversationRow]?
        private var lastReadAck = Date.distantPast
        private var adjustingPosition = false
        private var observers: [NSObjectProtocol] = []
        private var liveCorrectionScheduled = false
        private var pinScheduled = false
        private var appliedPrepSettled = false
        private var pendingLiveCorrections: Set<String> = []
        private let hoverState = MacConversationHoverState()
        private(set) var hoveredRowID: String?
        private weak var activeCopiedCell: MacMessageRowCell?
        private var activeHoverMonitor: Any?
        private weak var observedWindow: NSWindow?
        private var windowObservers: [NSObjectProtocol] = []
        private var inTableLayout = false
        #if DEBUG
        var debugSimulatedWindowPoint: NSPoint?
        #endif

        override init() {
            super.init()
            measurer.sizingOptions = []
        }

        func attach(scroll: ConversationScrollView, table: ConversationTableView) {
            self.scroll = scroll
            self.table = table
            let center = NotificationCenter.default
            scroll.contentView.postsBoundsChangedNotifications = true
            scroll.contentView.postsFrameChangedNotifications = true
            table.postsFrameChangedNotifications = true
            observers = [
                center.addObserver(forName: NSView.frameDidChangeNotification, object: table,
                                   queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.geometryDidChange() }
                },
                center.addObserver(forName: NSView.frameDidChangeNotification, object: scroll.contentView,
                                   queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.geometryDidChange() }
                },
                center.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView,
                                   queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.viewportDidScroll() }
                },
                center.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scroll,
                                   queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.liveScroll(started: true) }
                },
                center.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: scroll,
                                   queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.liveScroll(started: false) }
                },
            ]
            center.addObserver(self, selector: #selector(selectionDidChange(_:)),
                               name: NSTextView.didChangeSelectionNotification, object: nil)
        }

        func detach() {
            clearHoveredRow()
            removeWindowObservers()
            removeActiveHoverMonitor()
            reflowTask?.cancel()
            reflowTask = nil
            reflowBacklog.removeAll()
            reflowGeneration &+= 1
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            NotificationCenter.default.removeObserver(self, name: NSTextView.didChangeSelectionNotification,
                                                      object: nil)
            scroll?.contentView.postsBoundsChangedNotifications = false
            measurer.rootView = AnyView(EmptyView())
            rows.removeAll()
            indexByID.removeAll()
            rowContent = nil
            onPrepareMedia = nil
            table?.coordinator = nil
            scroll?.coordinator = nil
        }

        // MARK: Updates

        func update(_ view: MacConversationTable, environment: EnvironmentValues) {
            self.environment = environment
            if let document = environment.macConversationTextDocument {
                if let shared = document.tableRowHeights as? MacConversationRowHeights {
                    if shared !== heights { heights = shared }
                } else {
                    document.tableRowHeights = heights
                }
            }
            rowContent = view.rowContent
            onLoadEarlier = view.onLoadEarlier
            onFollowChange = view.onFollowChange
            onPrepareMedia = view.onPrepareMedia
            scrollToMessageID = view.$scrollToMessageID
            view.insetBridge?.coordinator = self
            let effectiveInsets = view.insetBridge?.latest ?? view.insets
            let renderChanged = renderKey != view.renderKey
            renderKey = view.renderKey
            // Settle insets before row updates so open/prepend pays at most one
            // native tile + anchor pass instead of two.
            let insetsChanged = updateSafeAreaInsets(effectiveInsets, shouldRestore: false)
            let rowsApplied = applyRows(view.rows, renderChanged: renderChanged, prepSettled: view.prepSettled)
            if insetsChanged, !rowsApplied {
                restore(followsLatest ? nil : currentAnchor())
            }
            if lastLatestRequest != view.scrollToLatestRequest {
                let isFirst = lastLatestRequest == nil
                lastLatestRequest = view.scrollToLatestRequest
                if !isFirst { requestLatest() }
            }
            if let target = view.scrollToMessageID {
                DispatchQueue.main.async { view.$scrollToMessageID.wrappedValue = nil }
                jump(to: target)
            }
            scheduleHistoryCheck()
        }

        func applySafeAreaInsets(_ edgeInsets: EdgeInsets) {
            _ = updateSafeAreaInsets(edgeInsets, shouldRestore: true)
        }

        @discardableResult
        private func updateSafeAreaInsets(_ edgeInsets: EdgeInsets, shouldRestore: Bool) -> Bool {
            let newInsets = NSEdgeInsets(top: edgeInsets.top + Space.base, left: 0,
                                         bottom: edgeInsets.bottom + Space.base, right: 0)
            guard let scroll, !NSEdgeInsetsEqual(scroll.contentInsets, newInsets) else { return false }
            let anchor = (shouldRestore && !followsLatest) ? currentAnchor() : nil
            insets = newInsets
            scroll.contentInsets = newInsets
            if shouldRestore { restore(anchor) }
            return true
        }

        @discardableResult
        private func applyRows(_ newRows: [MacConversationRow], renderChanged: Bool, prepSettled: Bool = false) -> Bool {
            guard let table else { return false }
            let settledNow = prepSettled && !appliedPrepSettled
            if !prepSettled { appliedPrepSettled = false }
            let old = rows
            // A retained pane can receive the same rows after TextKit preparation.
            // Its fallback measurements no longer describe the mounted text.
            let documentChanged = environment.macConversationTextDocument?.layoutRevision != appliedDocumentRevision
            appliedDocumentRevision = environment.macConversationTextDocument?.layoutRevision
            guard renderChanged || old != newRows || settledNow || documentChanged else { return false }
            let oldHadLoadError = old.contains {
                if case .loadError = $0.value { return true }
                return false
            }
            let newHasLoadError = newRows.contains {
                if case .loadError = $0.value { return true }
                return false
            }
            let oldTimelineIDs = old.compactMap { row -> String? in
                if case .timeline = row.value { return row.id }
                return nil
            }
            let newTimelineIDs = newRows.compactMap { row -> String? in
                if case .timeline = row.value { return row.id }
                return nil
            }
            if (oldHadLoadError && !newHasLoadError) || oldTimelineIDs != newTimelineIDs {
                autoLoadHeld = false
                lastHistoryLoadRows = nil
            }
            let anchor = (canMeasure && !followsLatest) ? currentAnchor() : nil
            let oldIDs = old.map(\.id)
            let newIDs = newRows.map(\.id)
            rows = newRows
            indexByID = Dictionary(newRows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            heights.prune(keeping: indexByID)
            if oldIDs != newIDs {
                // A structural change updates the row sequence; the width sweep's
                // remaining ids are no longer a valid work list.
                reflowBacklog.removeAll()
                reflowTask?.cancel()
                reflowTask = nil
                reflowGeneration &+= 1
            }
            if oldIDs == newIDs {
                if renderChanged {
                    // Pure style/text-scale change, no structural edit:
                    // measuring every row synchronously costs ~270 ms at 120
                    // rows (W2 2026-11-16), so rewrap the viewport now and
                    // settle the rest in post-interaction batches. Offscreen
                    // rows are briefly stale by owner decision, then exact.
                    reflowRenderChange()
                } else {
                    var changed = IndexSet()
                    for index in newRows.indices {
                        let row = newRows[index]
                        if row != old[index]
                            || heights.measured[row.id]?.key.content != contentKey(for: row, isFirst: index == 0) {
                            changed.insert(index)
                        }
                    }
                    // The table also keeps prepared rows outside the viewport;
                    // every realized row must show its current content.
                    if !canMeasure {
                        needsRemeasure = true
                        needsReloadRealized = true
                    } else {
                        var realized = IndexSet()
                        table.enumerateAvailableRowViews { _, row in realized.insert(row) }
                        let stale = staleRealizedRows(in: realized, changed: changed)
                        withoutAnimation {
                            // Settle AppKit's offscreen insertion estimates, but also
                            // replace visible fallback cells whose native text is ready.
                            let refresh = settledNow && followsLatest && canMeasure
                                ? IndexSet(integersIn: newRows.indices) : changed
                            if !refresh.isEmpty {
                                table.noteHeightOfRows(withIndexesChanged: refresh)
                            }
                            if !stale.isEmpty {
                                table.reloadData(forRowIndexes: stale, columnIndexes: IndexSet(integer: 0))
                            }
                        }
                    }
                }
            } else if applyIncrementalStructuralDiff(table: table, old: old, oldIDs: oldIDs,
                                                     newRows: newRows, newIDs: newIDs,
                                                     renderChanged: renderChanged) {
                if settledNow && followsLatest && canMeasure {
                    appliedPrepSettled = true
                }
            } else {
                // Initial load, prepends/middle structural edits (which trigger
                // macOS 13+ NSTableView offscreen row-height estimation and
                // strand realized NSTableRowViews if applied via insertRows),
                // wholesale replacement, or hidden/unmeasured tables.
                if !canMeasure { needsRemeasure = true }
                withoutAnimation { table.reloadData() }
            }
            if prepSettled { appliedPrepSettled = true }
            restore(anchor)
            syncHoveredRow(animated: false)
            return true
        }

        /// Apply tail-only contiguous append/removal via native `NSTableView`
        /// updates so streaming replies, new messages and footer toggles never
        /// rebuild realized visible cells.
        ///
        /// Prepends and middle edits (`suffix > 0`) intentionally return `false`
        /// so the caller uses `reloadData()`: on macOS 13–27, `insertRows(at:)`
        /// above realized rows estimates offscreen heights from the rolling
        /// average instead of calling `heightOfRow` and leaves realized
        /// `NSTableRowView`s stranded thousands of points away from
        /// `table.rect(ofRow:)` (causing blank viewports and bottom clipping
        /// behind the composer bar).
        private func applyIncrementalStructuralDiff(
            table: ConversationTableView,
            old: [MacConversationRow],
            oldIDs: [String],
            newRows: [MacConversationRow],
            newIDs: [String],
            renderChanged: Bool
        ) -> Bool {
            guard canMeasure, !renderChanged, !old.isEmpty, table.numberOfRows == old.count else {
                return false
            }
            let minCount = min(oldIDs.count, newIDs.count)
            var prefix = 0
            while prefix < minCount, oldIDs[prefix] == newIDs[prefix] {
                prefix += 1
            }
            if newRows.count > old.count, prefix == old.count {
                let inserted = IndexSet(integersIn: old.count..<newRows.count)
                var changedPreserved = IndexSet()
                for i in 0..<prefix {
                    if newRows[i] != old[i]
                        || heights.measured[newRows[i].id]?.key.content != contentKey(for: newRows[i], isFirst: i == 0) {
                        changedPreserved.insert(i)
                    }
                }
                withoutAnimation {
                    table.beginUpdates()
                    table.insertRows(at: inserted, withAnimation: [])
                    table.endUpdates()
                    let toMeasure = inserted.union(changedPreserved)
                    var realized = IndexSet()
                    table.enumerateAvailableRowViews { _, row in realized.insert(row) }
                    if !toMeasure.isEmpty {
                        table.noteHeightOfRows(withIndexesChanged: toMeasure)
                    }
                    let stale = staleRealizedRows(in: realized, changed: changedPreserved)
                    if !stale.isEmpty {
                        table.reloadData(forRowIndexes: stale, columnIndexes: IndexSet(integer: 0))
                    }
                }
                return true
            }
            if newRows.count < old.count, prefix == newRows.count {
                let removed = IndexSet(integersIn: newRows.count..<old.count)
                var changedPreserved = IndexSet()
                for i in 0..<prefix {
                    if newRows[i] != old[i]
                        || heights.measured[newRows[i].id]?.key.content != contentKey(for: newRows[i], isFirst: i == 0) {
                        changedPreserved.insert(i)
                    }
                }
                withoutAnimation {
                    table.beginUpdates()
                    table.removeRows(at: removed, withAnimation: [])
                    table.endUpdates()
                    var realized = IndexSet()
                    table.enumerateAvailableRowViews { _, row in realized.insert(row) }
                    if !changedPreserved.isEmpty {
                        table.noteHeightOfRows(withIndexesChanged: changedPreserved)
                    }
                    let stale = staleRealizedRows(in: realized, changed: changedPreserved)
                    if !stale.isEmpty {
                        table.reloadData(forRowIndexes: stale, columnIndexes: IndexSet(integer: 0))
                    }
                }
                return true
            }
            return false
        }

        // MARK: Heights

        private var canMeasure: Bool {
            guard let table, let scroll, table.window != nil, !table.isHiddenOrHasHiddenAncestor else { return false }
            return scroll.contentView.bounds.width > 1 && rowWidth > 1
        }

        /// The single native column spans the clip view, even when its row
        /// content is centered in a narrower readable column.
        private var rowWidth: CGFloat {
            table?.tableColumns.first?.width ?? 0
        }

        private var measurementWidth: CGFloat { measurementWidth(for: rowWidth) }

        private func measurementWidth(for columnWidth: CGFloat) -> CGFloat {
            guard let readableWidth = ChatLayout.readableWidth else { return columnWidth }
            return min(columnWidth, readableWidth * environment.interfaceScale + 2 * Self.rowHorizontalPadding)
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard rows.indices.contains(row) else { return 1 }
            let item = rows[row]
            let width = measurementWidth
            #if DEBUG
            MacConversationTableCounters.heightQueries &+= 1
            #endif
            guard canMeasure, let contentKey = contentKey(for: item, isFirst: row == 0) else {
                // Hidden or not yet sized: keep the last known height and
                // measure every row before this table is next laid out.
                needsRemeasure = true
                return heights.measured[item.id]?.height ?? 1
            }
            let key = HeightKey(content: contentKey, width: width)
            if let cached = heights.measured[item.id], cached.key == key { return cached.height }
            #if DEBUG
            MacConversationTableCounters.heightMisses &+= 1
            #endif
            let height = measure(item, isFirst: row == 0, width: width)
            heights.measured[item.id] = Measured(key: key, height: height)
            // One delegate query must not acknowledge a width change for all
            // rows. tableWillLayout invalidates the table-wide geometry.
            return height
        }

        private func measure(_ row: MacConversationRow, isFirst: Bool, width: CGFloat) -> CGFloat {
            if let descriptor = row.nativeMessage,
               let renderKey,
               let document = environment.macConversationTextDocument,
               document.container(for: descriptor.seq) != nil {
                #if DEBUG
                let w1Start = DispatchTime.now().uptimeNanoseconds
                #endif
                let height = NativeMessageGeometry.compute(
                    cellWidth: width,
                    descriptor: descriptor,
                    isFirst: isFirst,
                    interfaceScale: renderKey.interfaceScale,
                    sessionTextScale: renderKey.sessionTextScale,
                    document: document
                ).totalHeight
                #if DEBUG
                let w1Ms = Double(DispatchTime.now().uptimeNanoseconds - w1Start) / 1_000_000
                MacConversationTableCounters.measurements &+= 1
                MacConversationTableCounters.measureMs += w1Ms
                Self.w1BatchMeasures += 1
                Self.w1BatchMeasureMs += w1Ms
                #endif
                return height
            }
            measurer.rootView = content(for: row, isFirst: isFirst, measuring: true)
            #if DEBUG
            let w1Start = DispatchTime.now().uptimeNanoseconds
            #endif
            let size = measurer.sizeThatFits(in: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude))
            #if DEBUG
            let w1Ms = Double(DispatchTime.now().uptimeNanoseconds - w1Start) / 1_000_000
            MacConversationTableCounters.measurements &+= 1
            MacConversationTableCounters.measureMs += w1Ms
            Self.w1BatchMeasures += 1
            Self.w1BatchMeasureMs += w1Ms
            #endif
            guard size.height.isFinite, size.height > 0 else { return 1 }
            return ceil(size.height)
        }

        func tableWillLayout() {
            inTableLayout = true
            guard let table, let scroll, table.window != nil, !table.isHiddenOrHasHiddenAncestor, !measuringViewport else {
                return
            }
            let clipWidth = scroll.contentView.bounds.width
            guard clipWidth > 1 else { return }
            if abs(clipWidth - fittedClipWidth) > 0.25 || abs(table.frame.width - clipWidth) > 0.25 {
                fittedClipWidth = clipWidth
                if abs(table.frame.width - clipWidth) > 0.25 {
                    table.frame.size.width = clipWidth
                }
                table.sizeLastColumnToFit()
            }
            guard canMeasure else { return }
            defer { scheduleHistoryCheck() }
            let width = measurementWidth
            guard needsRemeasure || needsReloadRealized || abs(width - measuredWidth) > 0.25 else {
                // Scrolling before the settle sweep can expose previously
                // offscreen rows. Bring them current before native tiling.
                if !reflowBacklog.isEmpty {
                    let stale = IndexSet(visibleRowIndexes().filter { needsHeight(at: $0, width: width) })
                    measureViewport(stale)
                }
                return
            }
            // Opening a conversation must never use estimated heights. Once
            // mounted, only rows that can be seen need measuring on each step.
            let firstPass = measuredWidth <= 1
            let shouldReloadRealized = needsReloadRealized
            needsRemeasure = false
            needsReloadRealized = false
            measuredWidth = width
            if firstPass {
                reflowBacklog.removeAll()
                reflowGeneration &+= 1
                reflowTask?.cancel()
                reflowTask = nil
                measureAllRows()
            } else {
                reflowViewportFirst()
            }
            if shouldReloadRealized {
                var realized = IndexSet()
                table.enumerateAvailableRowViews { _, row in realized.insert(row) }
                if !realized.isEmpty {
                    withoutAnimation {
                        table.reloadData(forRowIndexes: realized, columnIndexes: IndexSet(integer: 0))
                    }
                }
            }
        }

        func tableDidLayout() {
            inTableLayout = false
            if !measuringViewport {
                syncHoveredRow(animated: false)
            }
        }

        func tableDidMoveToWindow() {
            updateWindowObserversIfNeeded()
            if table?.window == nil {
                clearHoveredRow()
            }
            guard canMeasure else { return }
            healRealizedNativeCells()
            table?.needsLayout = true
        }

        func tableDidUnhide() {
            guard canMeasure else { return }
            healRealizedNativeCells()
            if needsRemeasure || needsReloadRealized {
                table?.needsLayout = true
            }
        }

        private func shouldUseNativeCell(for item: MacConversationRow) -> Bool {
            guard let descriptor = item.nativeMessage,
                  renderKey != nil,
                  let document = environment.macConversationTextDocument else { return false }
            return document.container(for: descriptor.seq) != nil
        }

        private func staleRealizedRows(in realized: IndexSet, changed: IndexSet) -> IndexSet {
            guard let table else { return [] }
            let document = environment.macConversationTextDocument
            var stale = realized.intersection(changed)
            for row in realized where rows.indices.contains(row) && !stale.contains(row) {
                let item = rows[row]
                let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false)
                if shouldUseNativeCell(for: item), let descriptor = item.nativeMessage, let document {
                    if let nativeCell = cell as? MacMessageRowCell {
                        nativeCell.ensureTextViewAttached()
                        if nativeCell.rowID != item.id || !nativeCell.matchesNativeBinding(seq: descriptor.seq, document: document) {
                            stale.insert(row)
                        }
                    } else {
                        stale.insert(row)
                    }
                } else if cell is MacMessageRowCell {
                    stale.insert(row)
                } else if let fallbackCell = cell as? RowCell {
                    fallbackCell.healTextMounts()
                }
            }
            return stale
        }

        private func healRealizedNativeCells() {
            guard let table else { return }
            table.enumerateAvailableRowViews { rowView, _ in
                guard rowView.numberOfColumns > 0 else { return }
                let cell = rowView.view(atColumn: 0)
                if let native = cell as? MacMessageRowCell {
                    native.ensureTextViewAttached()
                } else if let fallback = cell as? RowCell {
                    fallback.healTextMounts()
                }
            }
        }

        private func measureAllRows() {
            guard let table, !rows.isEmpty else { return }
            let anchor = followsLatest ? nil : currentAnchor()
            withoutAnimation {
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<rows.count))
            }
            restore(anchor)
        }

        /// Width changed while the reader is dragging: rewrap what is visible now
        /// and leave the rest of the conversation for after the drag settles.
        /// A text-scale change reuses this path: widths are unchanged but the
        /// full height keys are stale, so the same viewport-then-sweep
        /// scheduling applies.
        /// - Returns: whether there was a visible range to reflow.
        @discardableResult
        private func reflowViewportFirst() -> Bool {
            guard table != nil, !rows.isEmpty else { return false }
            reflowGeneration &+= 1
            reflowTask?.cancel()
            reflowTask = nil
            let visible = visibleRowIndexes()
            guard !visible.isEmpty else {
                // No realized viewport (hidden or mid-rebuild pane): fall back to
                // the exact pass rather than leaving rows at a stale width.
                reflowBacklog.removeAll()
                measureAllRows()
                return false
            }
            let measured = measureViewport(visible)
            reflowBacklog = rows.indices.reversed().compactMap { index in
                needsHeight(at: index, width: measuredWidth) ? rows[index].id : nil
            }
            #if DEBUG
            MacConversationTableCounters.reflows &+= 1
            MacConversationTableCounters.reflowLow = measured.first ?? 0
            MacConversationTableCounters.reflowHigh = (measured.last ?? -1) + 1
            MacConversationTableCounters.deferredRemeasures &+= reflowBacklog.count
            #endif
            scheduleReflowSweep()
            return true
        }

        private func needsHeight(at index: Int, width: CGFloat) -> Bool {
            let row = rows[index]
            guard let cached = heights.measured[row.id] else { return true }
            // A width mismatch already settles staleness, and the backlog scan
            // over every row must not build a full content key per row per step.
            if abs(cached.key.width - width) > 0.25 { return true }
            guard let content = contentKey(for: row, isFirst: index == 0) else { return true }
            // Staleness includes style and content; zoom can leave the width unchanged.
            return cached.key != HeightKey(content: content, width: width)
        }

        @discardableResult
        private func measureViewport(_ indexes: IndexSet) -> IndexSet {
            guard let table, !indexes.isEmpty else { return [] }
            measuringViewport = true
            defer { measuringViewport = false }
            let anchor = followsLatest ? nil : currentAnchor()
            var visible = indexes
            var measured = IndexSet()
            while !visible.isEmpty {
                withoutAnimation { table.noteHeightOfRows(withIndexesChanged: visible) }
                restore(anchor)
                measured.formUnion(visible)
                // Widening can reveal more rows after heights shrink. Measure
                // them too, without taxing every step for offscreen neighbors.
                visible = visibleRowIndexes().subtracting(measured)
            }
            return measured
        }

        /// Pure style/text-scale change over unchanged row ids: rewrap the
        /// viewport now, settle the rest in the sweep. noteHeightOfRows
        /// re-measures heights but does not rebuild row content, so every
        /// realized row is also reloaded to show the new style; heights inside
        /// the viewport range are already exact, which leaves only the few
        /// realized rows outside it to be measured here.
        private func reflowRenderChange() {
            guard let table else { return }
            guard canMeasure else {
                // Hidden/dormant pane: defer remeasure and cell reload until
                // reveal so layout is never suppressed by a hidden host view.
                needsRemeasure = true
                needsReloadRealized = true
                reflowBacklog.removeAll()
                reflowTask?.cancel()
                reflowTask = nil
                reflowGeneration &+= 1
                return
            }
            // Interface zoom moves the readable cap even if the native column
            // stays the same width. Use that new width for the deferred sweep.
            if measuredWidth > 1 { measuredWidth = measurementWidth }
            _ = reflowViewportFirst()
            var realized = IndexSet()
            table.enumerateAvailableRowViews { _, row in realized.insert(row) }
            guard !realized.isEmpty else { return }
            withoutAnimation {
                table.reloadData(forRowIndexes: realized, columnIndexes: IndexSet(integer: 0))
            }
        }

        /// Drained after the drag stops, bottom-first so heights that only change
        /// the content length cannot shift the reading position.
        private func scheduleReflowSweep() {
            guard !reflowBacklog.isEmpty else { return }
            let generation = reflowGeneration
            reflowTask = Task { @MainActor [weak self] in
                // Every new width step cancels this task, so a drag costs one
                // sweep instead of one sweep per step.
                try? await Task.sleep(for: .milliseconds(140))
                guard !Task.isCancelled, let self, generation == self.reflowGeneration else { return }
                await self.drainReflow(generation: generation)
            }
        }

        private func drainReflow(generation: Int) async {
            guard let table else {
                reflowBacklog.removeAll()
                return
            }
            while !reflowBacklog.isEmpty, generation == reflowGeneration {
                guard abs(measurementWidth - measuredWidth) <= 0.25 else {
                    // The reader changed the width again; that pass owns the rewrite.
                    reflowBacklog.removeAll()
                    return
                }
                // A hidden or rebuilt table cannot host a measurement; the rows
                // keep their last height until the table is measurable again.
                guard canMeasure else { return }
                let count = min(Self.reflowBatchRows, reflowBacklog.count)
                let chunk = reflowBacklog.suffix(count)
                reflowBacklog.removeLast(count)
                let indexes = IndexSet(chunk.compactMap { indexByID[$0] }
                    .filter { needsHeight(at: $0, width: measuredWidth) })
                guard !indexes.isEmpty else { continue }
                // The table owns its row-height cache, so it must be the one to
                // invalidate: handing it these indexes makes it re-ask this
                // batch's heights now, and only this batch's.
                let anchor = followsLatest ? nil : currentAnchor()
                withoutAnimation { table.noteHeightOfRows(withIndexesChanged: indexes) }
                restore(anchor)
                #if DEBUG
                MacConversationTableCounters.reflowBatches &+= 1
                #endif
                // Let input, display and scrolling run between batches.
                await Task.yield()
            }
            if generation == reflowGeneration { reflowBacklog.removeAll() }
        }

        /// A displayed row reports its natural height. It only differs from the
        /// measured one when the row's own state changed (an image finished
        /// loading, a question was expanded); apply that as a content change.
        fileprivate func row(_ id: String, content: ContentKey?, reportedHeight height: CGFloat, width: CGFloat) {
            // Reports from a cell still showing older message content are not news.
            // Allow live height corrections even if `renderKey` metadata (e.g.
            // media availability/generation) refreshed after the cell mounted, as
            // long as the cell still displays this row's current value at this width.
            guard table != nil, abs(width - rowWidth) <= 0.5,
                  let index = indexByID[id], rows.indices.contains(index),
                  let content, rows[index].value == content.value,
                  let measured = heights.measured[id],
                  abs(measured.key.width - measurementWidth(for: width)) <= 0.5,
                  abs(measured.height - ceil(height)) > 0.5 else { return }
            let liveKey = contentKey(for: rows[index], isFirst: index == 0)
            if let liveKey, measured.key.content != liveKey {
                heights.measured[id] = Measured(
                    key: HeightKey(content: liveKey, width: measured.key.width),
                    height: ceil(height)
                )
            } else {
                heights.measured[id]?.height = ceil(height)
            }
            #if DEBUG
            MacConversationTableCounters.liveCorrections &+= 1
            #endif
            pendingLiveCorrections.insert(rows[index].id)
            guard !liveCorrectionScheduled else { return }
            liveCorrectionScheduled = true
            // Never change row heights inside the table's own layout pass.
            DispatchQueue.main.async { [weak self] in
                guard let self, let table = self.table else { return }
                self.liveCorrectionScheduled = false
                let indexes = IndexSet(self.pendingLiveCorrections.compactMap { self.indexByID[$0] })
                self.pendingLiveCorrections.removeAll()
                let anchor = self.followsLatest ? nil : self.currentAnchor()
                self.withoutAnimation { table.noteHeightOfRows(withIndexesChanged: indexes) }
                self.restore(anchor)
            }
        }

        // MARK: Cells

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard rows.indices.contains(row) else { return nil }
            #if DEBUG
            let w1Start = DispatchTime.now().uptimeNanoseconds
            #endif
            let item = rows[row]
            if let descriptor = item.nativeMessage,
               let renderKey,
               let document = environment.macConversationTextDocument,
               document.container(for: descriptor.seq) != nil {
                let cell: MacMessageRowCell
                #if DEBUG
                let w1IsNew: Bool
                if let reused = tableView.makeView(withIdentifier: MacMessageRowCell.identifier, owner: nil) as? MacMessageRowCell {
                    cell = reused
                    w1IsNew = false
                } else {
                    cell = MacMessageRowCell()
                    w1IsNew = true
                }
                #else
                if let reused = tableView.makeView(withIdentifier: MacMessageRowCell.identifier, owner: nil) as? MacMessageRowCell {
                    cell = reused
                } else {
                    cell = MacMessageRowCell()
                }
                #endif
                cell.onDidCopy = { [weak self] copiedCell in
                    self?.noteCellDidCopy(copiedCell)
                }
                cell.configure(
                    rowID: item.id,
                    descriptor: descriptor,
                    isFirst: row == 0,
                    isHovered: hoveredRowID == item.id,
                    interfaceScale: renderKey.interfaceScale,
                    sessionTextScale: renderKey.sessionTextScale,
                    colorScheme: renderKey.colorScheme,
                    document: document,
                    mediaAvailable: renderKey.mediaAvailable,
                    mediaGeneration: renderKey.mediaGeneration,
                    onPrepareMedia: onPrepareMedia
                )
                #if DEBUG
                Self.w1NoteViewFor((Double(DispatchTime.now().uptimeNanoseconds - w1Start) / 1_000_000), isNew: w1IsNew)
                #endif
                return cell
            }
            let cell: RowCell
            #if DEBUG
            let w1IsNew: Bool
            if let reused = tableView.makeView(withIdentifier: RowCell.identifier, owner: nil) as? RowCell {
                cell = reused
                w1IsNew = false
            } else {
                cell = RowCell()
                w1IsNew = true
                // macOS 27 SwiftUI keeps hover/tooltip hit-test references to
                // hosting views; one freed while its window lives crashes the
                // next mouse movement. Cells live as long as the table (the
                // pool is bounded by the rows realized at once).
                cells.append(cell)
            }
            #else
            if let reused = tableView.makeView(withIdentifier: RowCell.identifier, owner: nil) as? RowCell {
                cell = reused
            } else {
                cell = RowCell()
                // macOS 27 SwiftUI keeps hover/tooltip hit-test references to
                // hosting views; one freed while its window lives crashes the
                // next mouse movement. Cells live as long as the table (the
                // pool is bounded by the rows realized at once).
                cells.append(cell)
            }
            #endif
            cell.show(content(for: item, isFirst: row == 0, measuring: false), id: item.id)
            #if DEBUG
            Self.w1NoteViewFor((Double(DispatchTime.now().uptimeNanoseconds - w1Start) / 1_000_000), isNew: w1IsNew)
            #endif
            return cell
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

        private func contentKey(for row: MacConversationRow, isFirst: Bool) -> ContentKey? {
            guard let renderKey else { return nil }
            let text = row.nativeMessage.flatMap { environment.macConversationTextDocument?.text(for: $0.seq) }
            return ContentKey(value: row.value, mediaRevision: row.mediaRevision,
                              nativeMessage: row.nativeMessage, nativeTextIdentity: text.map(ObjectIdentifier.init),
                              isFirst: isFirst,
                              render: renderKey)
        }

        private func content(for row: MacConversationRow, isFirst: Bool, measuring: Bool) -> AnyView {
            let base = rowContent?(row) ?? AnyView(EmptyView())
            let contentKey = contentKey(for: row, isFirst: isFirst)
            let content = base
                .frame(maxWidth: .infinity, alignment: .leading)
                .chatReadableColumn()
                // The lazy stack's spacing and content margins, now per row.
                .interfacePadding(.top, isFirst ? 0 : Space.xs)
                .padding(.horizontal, Self.rowHorizontalPadding)
                .environment(\.macRowMeasurement, measuring)
            guard !measuring else {
                return AnyView(
                    content
                        .modifier(InheritedEnvironment(environment: environment, hoverState: nil))
                        .id("\(row.id)|\(row.mediaRevision)")
                )
            }
            let id = row.id
            return AnyView(
                content
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] size in
                        self?.row(id, content: contentKey, reportedHeight: size.height, width: size.width)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .modifier(InheritedEnvironment(environment: environment, hoverState: hoverState))
                    // A reused cell must realize this row's own views.
                    .id(id)
            )
        }

        // MARK: Position

        var navigationPosition: (id: String?, offset: CGFloat, followsLatest: Bool) {
            let anchor = currentAnchor()
            return (anchor?.id, anchor?.offset ?? 0, followsLatest)
        }

        /// Reuse row/offset anchoring after a browser return, including reflow.
        @discardableResult
        func restoreNavigationPosition(id: String?, offset: CGFloat, followsLatest: Bool) -> Bool {
            guard !rows.isEmpty, followsLatest || id.map({ indexByID[$0] != nil }) == true else { return false }
            setFollowsLatest(followsLatest)
            userHasScrolled = !followsLatest
            restore(id.map { Anchor(id: $0, offset: offset) })
            return true
        }

        private var visibleRect: NSRect {
            scroll?.contentView.documentVisibleRect ?? .zero
        }

        /// The reading viewport, excluding the content insets.
        private var readingRect: NSRect {
            guard let clip = scroll?.contentView else { return .zero }
            let bounds = clip.bounds
            return NSRect(x: bounds.minX, y: bounds.minY + insets.top, width: bounds.width,
                          height: max(bounds.height - insets.top - insets.bottom, 0))
        }

        /// Height of the rows themselves; the table frame also stretches to
        /// fill a viewport taller than the conversation.
        private var contentHeight: CGFloat {
            guard let table, !rows.isEmpty else { return 0 }
            return table.rect(ofRow: rows.count - 1).maxY
        }

        private func visibleRowIndexes() -> IndexSet {
            guard let table else { return [] }
            let range = table.rows(in: visibleRect)
            guard range.location != NSNotFound, range.length > 0 else { return [] }
            return IndexSet(integersIn: range.location..<min(rows.count, range.location + range.length))
        }

        private func readingRowIndexes() -> IndexSet {
            guard let table else { return [] }
            let range = table.rows(in: readingRect)
            guard range.location != NSNotFound, range.length > 0 else { return [] }
            return IndexSet(integersIn: range.location..<min(rows.count, range.location + range.length))
        }

        private func currentAnchor() -> Anchor? {
            guard let table, let first = readingRowIndexes().first, rows.indices.contains(first) else { return nil }
            return Anchor(id: rows[first].id, offset: table.rect(ofRow: first).minY - readingRect.minY)
        }

        /// Keeps what the reader sees: the latest edge while following,
        /// otherwise the anchored row's place in the viewport.
        private func restore(_ anchor: Anchor?) {
            guard let table, canMeasure else { return }
            // Row height changes resize the table lazily; position against
            // the size the reader is about to see.
            table.tile()
            if followsLatest {
                pinToLatest()
            } else if let anchor, let index = indexByID[anchor.id] {
                setReadingTop(table.rect(ofRow: index).minY - anchor.offset)
            }
        }

        private var overflows: Bool {
            ChatLatestFollowPolicy.shouldScrollToEdge(contentHeight: contentHeight,
                                                      containerHeight: readingRect.height)
        }

        /// Short conversations rest at the top; longer ones show their end.
        private func pinToLatest() {
            guard let table, table.numberOfRows > 0 else { return }
            if overflows {
                setReadingTop(contentHeight - readingRect.height)
            } else {
                setReadingTop(0)
            }
        }

        private func setReadingTop(_ y: CGFloat) {
            guard let scroll else { return }
            let clip = scroll.contentView
            let maxTop = max(contentHeight - readingRect.height, 0)
            let origin = NSPoint(x: clip.bounds.minX, y: min(max(y, 0), maxTop) - insets.top)
            guard abs(clip.bounds.origin.y - origin.y) > 0.25 else { return }
            adjustingPosition = true
            defer { adjustingPosition = false }
            clip.scroll(to: origin)
            scroll.reflectScrolledClipView(clip)
        }

        private func setFollowsLatest(_ value: Bool) {
            guard followsLatest != value else { return }
            followsLatest = value
            let report = onFollowChange
            DispatchQueue.main.async { report?(value) }
        }

        private func requestLatest() {
            setFollowsLatest(true)
            pinToLatest()
        }

        func showLatest() { requestLatest() }

        // MARK: Reader scrolling

        func readerScrollWillChange(phase: NSEvent.Phase, momentum: NSEvent.Phase) {
            if phase.contains(.began) || phase.contains(.mayBegin) || (phase.isEmpty && momentum.isEmpty) {
                isReaderScrolling = true
                if !userHasScrolled { userHasScrolled = true }
                autoLoadHeld = false
                lastHistoryLoadRows = nil
                acknowledgeRead(force: phase.contains(.began))
            }
        }

        func readerScrollDidChange(phase: NSEvent.Phase, momentum: NSEvent.Phase) {
            let discrete = phase.isEmpty && momentum.isEmpty
            if discrete || momentum.contains(.ended) || momentum.contains(.cancelled)
                || (phase.contains(.ended) && momentum.isEmpty) || phase.contains(.cancelled) {
                updateFollowFromViewport()
                if discrete || momentum.contains(.ended) || momentum.contains(.cancelled) {
                    isReaderScrolling = false
                }
            }
            // At the top, a wheel can leave clip bounds unchanged. The input
            // still requests earlier history; a bounds notification is optional.
            scheduleHistoryCheck()
        }

        private func liveScroll(started: Bool) {
            if started {
                isReaderScrolling = true
                if !userHasScrolled { userHasScrolled = true }
                autoLoadHeld = false
                lastHistoryLoadRows = nil
            } else {
                updateFollowFromViewport()
                isReaderScrolling = false
            }
            scheduleHistoryCheck()
        }

        /// Content or viewport size changed outside a row update (layout,
        /// window or pane resize): keep the latest edge while following.
        /// Deferred: scrolling inside the table's own layout pass is unsafe.
        private func geometryDidChange() {
            scheduleHistoryCheck()
            guard followsLatest, !isReaderScrolling, !pinScheduled else { return }
            pinScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pinScheduled = false
                if self.followsLatest, !self.isReaderScrolling { self.pinToLatest() }
            }
        }

        private func viewportDidScroll() {
            #if DEBUG
            Self.w1CloseBatch()
            #endif
            publishInspection()
            if !measuringViewport {
                syncHoveredRow(animated: false)
            }
            guard !adjustingPosition, !measuringViewport else { return }
            if !reflowBacklog.isEmpty { table?.needsLayout = true }
            if isReaderScrolling {
                updateFollowFromViewport()
                acknowledgeRead(force: false)
            }
            loadEarlierIfReading()
        }

        private func updateFollowFromViewport() {
            let distance = contentHeight - readingRect.maxY
            setFollowsLatest(distance <= 44)
        }

        private func acknowledgeRead(force: Bool) {
            guard force || Date.now.timeIntervalSince(lastReadAck) > 1.5 else { return }
            lastReadAck = Date.now
            environment.conversationScrollReadAction()
        }

        @objc private func selectionDidChange(_ note: Notification) {
            guard followsLatest, let view = note.object as? NSTextView,
                  let table, view.isDescendant(of: table),
                  view.window?.firstResponder === view, view.selectedRange().length > 0 else { return }
            // Selecting is reading: zoom or new rows must not move the selection away.
            setFollowsLatest(false)
        }

        /// Evaluate outside native tiling and after SwiftUI can publish a new
        /// slice. This also fills a short, unscrollable initial viewport.
        private func scheduleHistoryCheck() {
            guard !historyCheckScheduled else { return }
            historyCheckScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
                guard let self else { return }
                self.historyCheckScheduled = false
                self.loadEarlierIfReading()
            }
        }

        private func loadEarlierIfReading() {
            guard canMeasure, !needsRemeasure, measuredWidth > 1,
                  let load = onLoadEarlier, !isAutoLoading, !autoLoadHeld,
                  lastHistoryLoadRows != rows,
                  ChatAutoLoadEarlierPolicy.shouldLoad(
                      contentHeight: contentHeight,
                      containerHeight: readingRect.height,
                      distanceFromTop: max(0, readingRect.minY),
                      userHasScrolled: userHasScrolled
                  ) else { return }
            isAutoLoading = true
            lastHistoryLoadRows = rows
            Task { @MainActor [weak self] in
                let loaded = await load()
                guard let self else { return }
                if !loaded { self.autoLoadHeld = true }
                self.isAutoLoading = false
                if loaded { self.scheduleHistoryCheck() }
            }
        }

        // MARK: Jumps

        /// Prompt jumps land the target in one unanimated move (owner,
        /// 2026-10-19); row heights are exact, so no settle pass is needed.
        private func jump(to id: String) {
            guard table != nil, let index = indexByID[id] else { return }
            setFollowsLatest(false)
            userHasScrolled = true
            setReadingTop(jumpTarget(id, fallback: index))
            loadEarlierIfReading()
        }

        /// Lands the target row on the reading viewport's top edge.
        private func jumpTarget(_ id: String, fallback: Int) -> CGFloat {
            guard let table else { return 0 }
            return table.rect(ofRow: indexByID[id] ?? fallback).minY
        }

        // MARK: Single-Row Message Hover

        func pointerDidMove() {
            syncHoveredRow(animated: true)
        }

        func pointerDidExit() {
            clearHoveredRow()
        }

        func clearHoveredRow() {
            applyHoveredRow(id: nil, fallbackSeq: nil, animated: false)
        }

        #if DEBUG
        func simulatePointerForTesting(windowPoint: NSPoint?, animated: Bool = false) {
            debugSimulatedWindowPoint = windowPoint
            if windowPoint == nil {
                clearHoveredRow()
            } else {
                syncHoveredRow(animated: animated)
            }
        }
        #endif

        private func noteCellDidCopy(_ cell: MacMessageRowCell) {
            if let previous = activeCopiedCell, previous !== cell {
                previous.resetCopied()
            }
            activeCopiedCell = cell
        }

        private func syncHoveredRow(animated: Bool) {
            let resolved = resolveHoveredRow()
            applyHoveredRow(id: resolved?.id, fallbackSeq: resolved?.fallbackSeq, animated: animated)
        }

        private func resolveHoveredRow() -> (id: String, fallbackSeq: Int?)? {
            guard let scroll, let table, let window = table.window,
                  window.isVisible, !table.isHiddenOrHasHiddenAncestor else {
                return nil
            }
            let windowPoint: NSPoint
            #if DEBUG
            if let simulated = debugSimulatedWindowPoint {
                windowPoint = simulated
            } else {
                guard NSApp.isActive, window.isKeyWindow, window.attachedSheet == nil else {
                    return nil
                }
                windowPoint = window.mouseLocationOutsideOfEventStream
                let screenPoint = window.convertPoint(toScreen: windowPoint)
                if let children = window.childWindows {
                    for child in children where child.isVisible && !child.ignoresMouseEvents && child.frame.contains(screenPoint) {
                        return nil
                    }
                }
            }
            #else
            guard NSApp.isActive, window.isKeyWindow, window.attachedSheet == nil else {
                return nil
            }
            windowPoint = window.mouseLocationOutsideOfEventStream
            let screenPoint = window.convertPoint(toScreen: windowPoint)
            if let children = window.childWindows {
                for child in children where child.isVisible && !child.ignoresMouseEvents && child.frame.contains(screenPoint) {
                    return nil
                }
            }
            #endif

            let clip = scroll.contentView
            let clipPoint = clip.convert(windowPoint, from: nil)
            guard readingRect.contains(clipPoint) else { return nil }

            if let contentView = window.contentView {
                let hitPoint = contentView.superview?.convert(windowPoint, from: nil) ?? windowPoint
                guard let hitView = contentView.hitTest(hitPoint),
                      hitView === scroll || hitView.isDescendant(of: scroll) else {
                    return nil
                }
            }

            let tablePoint = table.convert(windowPoint, from: nil)
            let rowIndex = table.row(at: tablePoint)
            guard rows.indices.contains(rowIndex) else { return nil }
            let item = rows[rowIndex]

            if let native = item.nativeMessage {
                guard let source = native.copySource, !source.allSatisfy(\.isWhitespace) else { return nil }
                guard let cell = table.view(atColumn: 0, row: rowIndex, makeIfNecessary: false) as? MacMessageRowCell else {
                    return nil
                }
                let cellPoint = cell.convert(windowPoint, from: nil)
                guard cell.containsHoverPoint(cellPoint) else { return nil }
                return (item.id, nil)
            }

            if case .timeline(.message(let message), _, _) = item.value,
               let source = message.chatBodyText,
               !source.allSatisfy(\.isWhitespace) {
                return (item.id, message.seq)
            }

            return nil
        }

        private func applyHoveredRow(id newID: String?, fallbackSeq newFallbackSeq: Int?, animated: Bool) {
            let oldID = hoveredRowID
            hoveredRowID = newID

            if let table {
                if oldID != newID, let oldID, let oldIndex = indexByID[oldID],
                   oldIndex < table.numberOfRows,
                   let oldCell = table.view(atColumn: 0, row: oldIndex, makeIfNecessary: false) as? MacMessageRowCell {
                    oldCell.setHovered(false, animated: false)
                }
                // Enforce the global single-row invariant across every realized cell in the pool.
                table.enumerateAvailableRowViews { rowView, _ in
                    guard rowView.numberOfColumns > 0,
                          let cell = rowView.view(atColumn: 0) as? MacMessageRowCell else { return }
                    if let newID, cell.rowID == newID {
                        cell.setHovered(true, animated: animated)
                    } else {
                        cell.forceUnhoverIfNeeded()
                    }
                }
                if let newID, let newIndex = indexByID[newID],
                   newIndex < table.numberOfRows,
                   let newCell = table.view(atColumn: 0, row: newIndex, makeIfNecessary: false) as? MacMessageRowCell {
                    newCell.setHovered(true, animated: animated)
                }
            }

            if hoverState.hoveredFallbackSeq != newFallbackSeq {
                if inTableLayout {
                    let target = newFallbackSeq
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.hoveredRowID == newID else { return }
                        if self.hoverState.hoveredFallbackSeq != target {
                            self.hoverState.hoveredFallbackSeq = target
                        }
                    }
                } else {
                    hoverState.hoveredFallbackSeq = newFallbackSeq
                }
            }

            if newID != nil {
                installActiveHoverMonitorIfNeeded()
            } else {
                removeActiveHoverMonitor()
            }
        }

        private func updateWindowObserversIfNeeded() {
            let currentWindow = table?.window
            guard observedWindow !== currentWindow else { return }
            removeWindowObservers()
            observedWindow = currentWindow
            guard let window = currentWindow else { return }
            let center = NotificationCenter.default
            windowObservers = [
                center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.clearHoveredRow() }
                },
                center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.clearHoveredRow() }
                },
                center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.clearHoveredRow() }
                },
            ]
        }

        private func removeWindowObservers() {
            windowObservers.forEach(NotificationCenter.default.removeObserver)
            windowObservers = []
            observedWindow = nil
        }

        private func installActiveHoverMonitorIfNeeded() {
            #if DEBUG
            if debugSimulatedWindowPoint != nil { return }
            #endif
            guard activeHoverMonitor == nil else { return }
            activeHoverMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
                MainActor.assumeIsolated {
                    self?.syncHoveredRow(animated: true)
                }
                return event
            }
        }

        private func removeActiveHoverMonitor() {
            if let monitor = activeHoverMonitor {
                NSEvent.removeMonitor(monitor)
                activeHoverMonitor = nil
            }
        }

        // MARK: Helpers

        private func withoutAnimation(_ body: () -> Void) {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                context.allowsImplicitAnimation = false
                body()
            }
        }

        #if DEBUG
        /// W1 attribution helpers. All batch state is DEBUG-only; the print
        /// gate keeps every other probe and test run quiet.
        fileprivate static func w1NoteViewFor(_ ms: Double, isNew: Bool) {
            MacConversationTableCounters.viewForCalls &+= 1
            MacConversationTableCounters.viewForMs += ms
            if ms > MacConversationTableCounters.viewForMaxMs { MacConversationTableCounters.viewForMaxMs = ms }
            if isNew { MacConversationTableCounters.viewForNewCells &+= 1 }
            w1BatchViews &+= 1
            if isNew { w1BatchNewCells &+= 1 }
            w1BatchViewMs += ms
            if ms > w1BatchViewMaxMs { w1BatchViewMaxMs = ms }
        }

        fileprivate static func w1NoteLayoutPass(_ ms: Double) {
            MacConversationTableCounters.layoutPasses &+= 1
            MacConversationTableCounters.layoutPassMs += ms
            if ms > MacConversationTableCounters.layoutMaxMs { MacConversationTableCounters.layoutMaxMs = ms }
            w1BatchLayouts &+= 1
            w1BatchLayoutMs += ms
        }

        fileprivate static func w1NoteRowLayout(_ ms: Double) {
            MacConversationTableCounters.rowLayouts &+= 1
            MacConversationTableCounters.rowLayoutMs += ms
            if ms > MacConversationTableCounters.rowLayoutMaxMs { MacConversationTableCounters.rowLayoutMaxMs = ms }
            w1BatchRowLayouts &+= 1
            w1BatchRowLayoutMs += ms
        }

        fileprivate static func w1NoteCellLayout(_ ms: Double) {
            w1BatchCellLayouts &+= 1
            w1BatchCellLayoutMs += ms
        }

        private static func w1CloseBatch() {
            w1BatchMakes = MacTextRowSwitchCounters.makes - w1PrevMakes
            w1BatchDismantles = MacTextRowSwitchCounters.dismantles - w1PrevDismantles
            w1BatchCorrections = MacConversationTableCounters.liveCorrections - w1PrevCorrections
            let active = w1BatchViews > 0 || w1BatchLayouts > 0 || w1BatchMeasures > 0
                || w1BatchRowLayouts > 0 || w1BatchCellLayouts > 0
                || w1BatchMakes > 0 || w1BatchDismantles > 0 || w1BatchCorrections > 0
            if Self.w1LogEnabled, active {
                print(String(format: "w1 batch #%d: views=%d newCells=%d viewFor=%6.1fms max=%5.1f layouts=%d layoutMs=%6.1f rowLayouts=%d rowMs=%7.1f cellLayouts=%d cellMs=%6.1f measures=%d measureMs=%5.1f makes=+%d dismantles=+%d corrections=+%d",
                             w1BatchIndex, w1BatchViews, w1BatchNewCells, w1BatchViewMs, w1BatchViewMaxMs,
                             w1BatchLayouts, w1BatchLayoutMs, w1BatchRowLayouts, w1BatchRowLayoutMs,
                             w1BatchCellLayouts, w1BatchCellLayoutMs,
                             w1BatchMeasures, w1BatchMeasureMs,
                             w1BatchMakes, w1BatchDismantles, w1BatchCorrections))
                fflush(stdout)
            }
            w1BatchIndex &+= 1
            w1BatchViews = 0
            w1BatchNewCells = 0
            w1BatchViewMs = 0
            w1BatchViewMaxMs = 0
            w1BatchLayouts = 0
            w1BatchLayoutMs = 0
            w1BatchRowLayouts = 0
            w1BatchRowLayoutMs = 0
            w1BatchCellLayouts = 0
            w1BatchCellLayoutMs = 0
            w1BatchMeasures = 0
            w1BatchMeasureMs = 0
            w1PrevMakes = MacTextRowSwitchCounters.makes
            w1PrevDismantles = MacTextRowSwitchCounters.dismantles
            w1PrevCorrections = MacConversationTableCounters.liveCorrections
            w1BatchMakes = 0
            w1BatchDismantles = 0
            w1BatchCorrections = 0
        }
        #endif

        private func publishInspection() {
            #if DEBUG
            guard let key = environment.macConversationTextDocument?.debugIdentity, let table else { return }
            let reading = readingRect
            let ids = readingRowIndexes().map { rows[$0].id }
            MacChatScrollGeometryProbe.latest[key, default: [:]].merge([
                "visibleMinY": reading.minY - insets.top,
                "readingMinY": reading.minY, "insetsTop": insets.top,
                "visibleHeight": scroll?.contentView.bounds.height ?? 0, "wheelEvents": MacConversationTableCounters.wheelEvents,
                "contentHeight": contentHeight, "tableHeight": table.frame.height, "bottomInset": insets.bottom,
                "followsLatest": followsLatest, "latestID": rows.last?.id ?? "", "visibleIDs": ids,
                "measurements": MacConversationTableCounters.measurements,
                "columnWidth": table.tableColumns.first?.width ?? 0, "rowWidth": rowWidth,
                // Never query row views here: this runs inside table layout.
                "rowDetails": readingRowIndexes().map { index -> String in
                    let id = rows[index].id
                    return "\(id) h=\(table.rect(ofRow: index).height) measuredW=\(heights.measured[id]?.key.width ?? -1)"
                },
                "liveCorrections": MacConversationTableCounters.liveCorrections,
            ]) { $1 }
            #endif
        }
    }
}

/// Rows render in their own hosting views. Pass the specific values they read
/// (as the pane host does), never the whole environment of another graph.
private struct InheritedEnvironment: ViewModifier {
    let environment: EnvironmentValues
    let hoverState: MacConversationHoverState?

    func body(content: Content) -> some View {
        content
            .environment(\.interfaceScale, environment.interfaceScale)
            .environment(\.sessionTextScale, environment.sessionTextScale)
            .environment(\.colorScheme, environment.colorScheme)
            .environment(\.locale, environment.locale)
            .environment(\.calendar, environment.calendar)
            .environment(\.timeZone, environment.timeZone)
            .environment(\.layoutDirection, environment.layoutDirection)
            .environment(\.font, environment.font)
            .environment(\.controlSize, environment.controlSize)
            .environment(\.dynamicTypeSize, environment.dynamicTypeSize)
            .environment(\.macConversationTextDocument, environment.macConversationTextDocument)
            .environment(\.chatImageLoader, environment.chatImageLoader)
            .environment(\.chatWorkingDirectory, environment.chatWorkingDirectory)
            .environment(\.macConversationHoverState, hoverState)
    }
}

/// The conversation table inside the pane: content scrolls under the pane's
/// safe-area chrome (the composer) with the same insets the lazy stack used,
/// and the jump-to-latest control appears while reading history.
struct MacConversationScroller: View {
    var rows: [MacConversationRow]
    var renderKey: MacConversationRenderKey
    var rowContent: (MacConversationRow) -> AnyView
    var prepSettled: Bool = false
    var scrollToLatestRequest: Int
    @Binding var scrollToMessageID: String?
    var onLoadEarlier: (() async -> Bool)?
    var onFollowChange: (Bool) -> Void = { _ in }
    var onPrepareMedia: ((Int, String) -> Void)? = nil

    @Environment(\.macConversationDocumentRevision) private var documentRevision
    @State private var insetBridge = MacConversationInsetBridge()
    @State private var followsLatest = true
    @State private var latestBump = 0

    var body: some View {
        MacConversationTable(
            rows: rows,
            renderKey: renderKey,
            rowContent: rowContent,
            insetBridge: insetBridge,
            prepSettled: prepSettled,
            documentRevision: documentRevision,
            scrollToLatestRequest: scrollToLatestRequest + latestBump,
            scrollToMessageID: $scrollToMessageID,
            onLoadEarlier: onLoadEarlier,
            onFollowChange: { followsLatest = $0; onFollowChange($0) },
            onPrepareMedia: onPrepareMedia
        )
        .ignoresSafeArea(.container, edges: .vertical)
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { insetBridge.update($0) }
        .overlay(alignment: .bottom) {
            if !followsLatest {
                HStack {
                    Spacer(minLength: 0)
                    ChatJumpToLatestButton { latestBump += 1 }
                }
                .chatReadableColumn()
            }
        }
    }
}

#if DEBUG
/// Row measurement work and post-display corrections, for inspections.
@MainActor
enum MacConversationTableCounters {
    static var measurements = 0
    static var liveCorrections = 0
    static var wheelEvents = 0
    /// W1 first-scroll attribution: height cache behavior and realization cost.
    static var heightQueries = 0
    static var heightMisses = 0
    static var measureMs: Double = 0
    static var viewForCalls = 0
    static var viewForNewCells = 0
    static var viewForMs: Double = 0
    static var viewForMaxMs: Double = 0
    static var layoutPasses = 0
    static var layoutPassMs: Double = 0
    static var layoutMaxMs: Double = 0
    static var rowLayouts = 0
    static var rowLayoutMs: Double = 0
    static var rowLayoutMaxMs: Double = 0
    /// Rows postponed to a post-drag sweep on width changes.
    static var deferredRemeasures = 0
    static var reflows = 0
    static var reflowLow = 0
    static var reflowHigh = 0
    static var reflowBatches = 0
}
#endif
#endif

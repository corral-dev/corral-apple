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
    var measured: [String: MacConversationTable.Coordinator.Measured] = [:]

    /// Drop rows that left the conversation once they clearly outnumber it.
    func prune(keeping ids: [String: Int]) {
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

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

}

/// Rows render in their own hosting views. Pass the specific values they read
/// (as the pane host does), never the whole environment of another graph.
struct InheritedEnvironment: ViewModifier {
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

#if os(iOS)
import SwiftUI

struct SessionListContextActions {
    var runtimes: [RuntimeEntry] = []
    var runtimesLoaded = false
    var runtimesLoading = false
    var runtimesError: String? = nil
    var onRetryRuntimes: () -> Void = {}
    var access: String? = nil
    var clientReady = false
    var isBusy = false
    var supportsTerminal = false
    var supportsExport = false
    var supportsRestart = false
    var rememberedMode: SessionDetailMode = .chat
    var onSelectMode: ((SessionDetailMode) -> Void)? = nil
    var onFork: (() -> Void)? = nil
    var onHandoff: ((RuntimeEntry) -> Void)? = nil
    var onExport: (() -> Void)? = nil
    var onRestart: (() -> Void)? = nil
    var hostID: String? = nil
    var onCopyLink: (() -> Void)? = nil
    var onCopyCorralID: (() -> Void)? = nil
    var onCopyPath: (() -> Void)? = nil
}

/// The native row and swipe controls used by the host list, its search
/// results and its isolated UI fixture. `row` defaults to the list row.
struct SessionListItem<Row: View>: View {
    let session: SessionSummary
    var onPin: (() -> Void)? = nil
    let onStop: () -> Void
    let onDelete: (SessionSummary) -> Void
    var onOpen: (() -> Void)? = nil
    var showsDisclosureChevron: Bool = true
    var contextActions: SessionListContextActions? = nil
    @ViewBuilder let row: () -> Row

    @State private var pendingHandoff: RuntimeEntry?

    var body: some View {
        SessionDeletionRow(session: session, onDelete: onDelete) { confirmation in
            rowContent
            .listRowSeparator(.visible, edges: .bottom)
            .alignmentGuide(.listRowSeparatorLeading) { dimensions in
                dimensions[.leading] + SessionListLayout.separatorLeading
            }
            .listRowInsets(SessionListLayout.rowInsets)
            .swipeActions(edge: .leading) {
                if let onPin {
                    pinButton(action: onPin)
                        .tint(Palette.accent)
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                // This action asks; only the dialog's destructive action deletes.
                Button { confirmation.wrappedValue = true } label: {
                    Label("sessions.action.delete", systemImage: "trash")
                }
                .tint(.red)
                if session.live {
                    Button(action: onStop) {
                        Label("sessions.action.stop", systemImage: "stop.fill")
                    }
                    .tint(.gray)
                }
            }
            // Secondary click on iPad (and long press on iPhone): matches the
            // session More menu actions (owner request 2026-11-19).
            .contextMenu {
                if let contextActions {
                    SessionMenuItems(
                        session: session,
                        hostID: contextActions.hostID,
                        runtimes: contextActions.runtimes,
                        runtimesLoaded: contextActions.runtimesLoaded,
                        runtimesLoading: contextActions.runtimesLoading,
                        runtimesError: contextActions.runtimesError,
                        onRetryRuntimes: contextActions.onRetryRuntimes,
                        access: contextActions.access,
                        clientReady: contextActions.clientReady,
                        isBusy: contextActions.isBusy,
                        supportsExport: contextActions.supportsExport,
                        supportsRestart: contextActions.supportsRestart,
                        onPin: onPin,
                        onCopy: contextActions.onFork,
                        onHandoff: contextActions.onHandoff,
                        onPendingHandoff: { pendingHandoff = $0 },
                        onExport: contextActions.onExport,
                        onRestart: contextActions.onRestart,
                        onStop: onStop,
                        onCopyLink: contextActions.onCopyLink,
                        onCopyCorralID: contextActions.onCopyCorralID,
                        onCopyPath: contextActions.onCopyPath,
                        onRequestDelete: { confirmation.wrappedValue = true },
                        displayMode: contextActions.supportsTerminal && contextActions.onSelectMode != nil ? Binding(
                            get: { contextActions.rememberedMode },
                            set: { contextActions.onSelectMode?($0) }
                        ) : nil
                    )
                } else {
                    if let onPin {
                        pinButton(action: onPin)
                    }
                    if session.live {
                        Button(action: onStop) {
                            Label("sessions.action.stop", systemImage: "stop.fill")
                        }
                    }
                    Divider()
                    Button(role: .destructive) { confirmation.wrappedValue = true } label: {
                        Label("sessions.action.delete", systemImage: "trash")
                    }
                }
            }
            .confirmationDialog(
                "session.actions.handoff.confirm_title",
                isPresented: Binding(
                    get: { pendingHandoff != nil },
                    set: { if !$0 { pendingHandoff = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("session.actions.handoff.confirm") {
                    if let target = pendingHandoff {
                        pendingHandoff = nil
                        contextActions?.onHandoff?(target)
                    }
                }
                Button("action.cancel", role: .cancel) { pendingHandoff = nil }
            } message: {
                if let target = pendingHandoff {
                    let name = target.name?.isEmpty == false ? target.name! : Palette.runtimeDisplayName(target.id)
                    if SessionActionsMenu.needsKimiNotice(runtimeID: target.id) {
                        Text("session.actions.handoff.kimi_notice")
                    } else {
                        Text(String(
                            localized: "session.actions.handoff.confirm_message",
                            defaultValue: "Start a new \(name) session from this conversation?"
                        ))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var rowContent: some View {
        if let onOpen {
            // Drive row activation directly through a native Button instead of
            // NavigationLink(value:) + simultaneousGesture(TapGesture()).
            // On iOS/iPadOS, attaching TapGesture to a List row swallows the
            // inner Button/NavigationLink tap (rdar://FB16488816).
            // - Compact (iPhone): default List button style gives full-cell
            //   hit-testing and native press highlight.
            // - Regular (iPad): `.buttonStyle(.plain)` keeps the Button's tap
            //   independent of `List(selection:)` so both switching rows and
            //   re-tapping an already-selected row fire `onOpen`, while the
            //   outer `ForEach` `.tag(SessionRoute)` preserves selection
            //   highlight and keyboard arrow navigation.
            if showsDisclosureChevron {
                Button(action: onOpen) {
                    HStack(spacing: Space.xs) {
                        row()
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color(.tertiaryLabel))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .tint(.primary)
            } else {
                Button(action: onOpen) {
                    row()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } else {
            NavigationLink(value: SessionRoute(key: session.key)) {
                row()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .tag(SessionRoute(key: session.key))
        }
    }

    private func pinButton(action: @escaping () -> Void) -> some View {
        let isPinned = session.pinned == true || session.group?.pinned == true
        return Button(action: action) {
            Label(isPinned ? "sessions.action.unpin" : "sessions.action.pin",
                  systemImage: isPinned ? "pin.slash" : "pin")
        }
    }
}

extension SessionListItem where Row == SessionRowView {
    init(
        session: SessionSummary,
        onPin: (() -> Void)? = nil,
        onStop: @escaping () -> Void,
        onDelete: @escaping (SessionSummary) -> Void,
        onOpen: (() -> Void)? = nil,
        showsDisclosureChevron: Bool = true,
        contextActions: SessionListContextActions? = nil
    ) {
        self.init(
            session: session,
            onPin: onPin,
            onStop: onStop,
            onDelete: onDelete,
            onOpen: onOpen,
            showsDisclosureChevron: showsDisclosureChevron,
            contextActions: contextActions
        ) {
            SessionRowView(session: session)
        }
    }
}
#endif

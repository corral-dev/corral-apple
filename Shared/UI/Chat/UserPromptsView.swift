import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Large sheet of real user prompts for the open session (Your prompts on mobile).
struct UserPromptsView: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let prompts: [RichMessage]
    /// The tapped row's terminal jump status, shown in place of its time.
    var status: TerminalPromptRowStatus? = nil
    /// Whether the session allows composing new input (false for read-only pairings).
    var canInsertIntoComposer = true
    /// Returns whether the sheet stays open (a terminal prompt is being located).
    var onSelect: ((RichMessage) -> Bool)?
    var onCopy: ((RichMessage) -> Void)? = nil
    var onInsertIntoComposer: ((RichMessage) -> Void)? = nil
    var onCopyAll: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.sessionTextScale) private var sessionTextScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private static let listBottomID = "corral-user-prompts-list-bottom"

    var body: some View {
        NavigationStack {
            Group {
                if prompts.isEmpty {
                    ContentUnavailableView {
                        Label("session.detail.user_prompts.empty.title", systemImage: "text.bubble")
                    } description: {
                        Text("session.detail.user_prompts.empty.description")
                    }
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 0) {
                                LazyVStack(alignment: .leading, spacing: Space.sm * interfaceScale) {
                                    ForEach(Array(prompts.enumerated()), id: \.element.id) { index, prompt in
                                        Button {
                                            if onSelect?(prompt) != true { dismiss() }
                                        } label: {
                                            promptCard(index: index, prompt: prompt)
                                        }
                                        .buttonStyle(PressableButtonStyle())
                                        .contextMenu { promptRowContextMenu(for: prompt) }
                                        .accessibilityHint(Text("session.detail.user_prompts.jump_hint"))
                                    }
                                }
                                .interfacePadding(.horizontal, Space.base)
                                .interfacePadding(.vertical, Space.md)
                                Color.clear.frame(height: 1).id(Self.listBottomID)
                            }
                        }
                        .modifier(UserPromptsInitialAnchor())
                        .task(id: prompts.count) {
                            await Task.yield()
                            guard !Task.isCancelled, !prompts.isEmpty else { return }
                            proxy.scrollTo(Self.listBottomID, anchor: .bottom)
                        }
                    }
                }
            }
            .background(Palette.pageCanvas)
            .navigationTitle("session.detail.user_prompts")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .corralTrailing) {
                    if #available(iOS 26.0, macOS 26.0, *) {
                        Button(role: .close) {
                            dismiss()
                        }
                        .tint(.primary)
                    } else {
                        Button("action.dismiss", systemImage: "xmark") {
                            dismiss()
                        }
                        .labelStyle(.iconOnly)
                        .tint(.primary)
                    }
                }
            }
        }
        .environment(\.sessionTextScale, sessionTextScale)
    }

    private func promptCard(index: Int, prompt: RichMessage) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.lg * interfaceScale, style: .continuous)
        return HStack(alignment: .top, spacing: Space.md * interfaceScale) {
            Text("\(index + 1)")
                .interfaceFont(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Palette.userBubbleForeground)
                .interfaceFrame(width: 28, height: 28)
                .background(Palette.userBubble, in: Circle())
                .overlay {
                    Circle()
                        .strokeBorder(
                            Palette.accent.opacity(colorScheme == .dark ? 0.28 : 0.16),
                            lineWidth: 0.5
                        )
                        .allowsHitTesting(false)
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Space.xs * interfaceScale) {
                if status?.seq == prompt.seq, let kind = status?.kind {
                    TerminalPromptStatusLabel(kind: kind)
                        .interfaceFont(.caption)
                } else if let stamp = timeLabel(for: prompt) {
                    Text(stamp)
                        .interfaceFont(.caption)
                        .foregroundStyle(Palette.inkTertiary)
                        .monospacedDigit()
                }
                Text(promptDisplayText(prompt))
                    .sessionFont(.bubbleBody)
                    .foregroundStyle(Palette.inkPrimary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 4)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.leading)
                    .interfaceFrame(maxWidth: .infinity, alignment: .leading)
            }

            Image(systemName: "chevron.right")
                .interfaceFont(.caption.weight(.semibold))
                .foregroundStyle(Palette.inkTertiary)
                .interfacePadding(.top, 6)
                .accessibilityHidden(true)
        }
        .interfacePadding(Space.md)
        .background(Palette.assistantBubble, in: shape)
        .overlay {
            shape
                .strokeBorder(
                    Palette.inkPrimary.opacity(colorScheme == .dark ? 0.11 : 0.065),
                    lineWidth: 0.5
                )
                .allowsHitTesting(false)
        }
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.18 : 0.03),
            radius: 6,
            y: 2
        )
        .interfaceFrame(maxWidth: .infinity, alignment: .leading)
        .contentShape(shape)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(promptAccessibilityLabel(index: index, prompt: prompt))
    }

    private var hasCopyablePrompts: Bool {
        !UserPromptActions.copyAllText(from: prompts).isEmpty
    }

    @ViewBuilder
    private func promptRowContextMenu(for prompt: RichMessage) -> some View {
        let promptText = UserPromptActions.copyableText(for: prompt)
        Button {
            performCopy(prompt)
        } label: {
            Label("prompts.menu.copy", systemImage: "doc.on.doc")
        }
        .disabled(promptText.isEmpty)

        if let onInsertIntoComposer {
            Button {
                onInsertIntoComposer(prompt)
                dismiss()
            } label: {
                Label("prompts.menu.insert_into_composer", systemImage: "square.and.pencil")
            }
            .disabled(!canInsertIntoComposer || promptText.isEmpty)
        }

        Button {
            if onSelect?(prompt) != true { dismiss() }
        } label: {
            Label("prompts.menu.jump", systemImage: "arrow.turn.down.right")
        }

        Divider()

        Button {
            performCopyAll()
        } label: {
            Label("prompts.menu.copy_all", systemImage: "list.bullet.clipboard")
        }
        .disabled(!hasCopyablePrompts)
    }

    private func performCopy(_ prompt: RichMessage) {
        if let onCopy {
            onCopy(prompt)
            return
        }
        copyTextToPasteboard(UserPromptActions.copyableText(for: prompt))
    }

    private func performCopyAll() {
        if let onCopyAll {
            onCopyAll()
            return
        }
        copyTextToPasteboard(UserPromptActions.copyAllText(from: prompts))
    }

    private func copyTextToPasteboard(_ text: String) {
        guard !text.isEmpty else { return }
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }

    private func promptDisplayText(_ prompt: RichMessage) -> String {
        let body = (prompt.chatBodyText ?? prompt.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty { return body }
        if HostPasteAttachment.hasAttachments(in: prompt.text) || prompt.hasLocalImages {
            return String(localized: "chat.image.attachment_label")
        }
        return ""
    }

    private func promptAccessibilityLabel(index: Int, prompt: RichMessage) -> Text {
        let body = promptDisplayText(prompt)
        if let stamp = timeLabel(for: prompt) {
            return Text("\(index + 1). \(stamp). \(body)")
        }
        return Text("\(index + 1). \(body)")
    }

    private func timeLabel(for prompt: RichMessage) -> String? {
        guard let timestamp = prompt.timestamp, timestamp > 0 else { return nil }
        let date = Date(timeIntervalSince1970: timestamp)
        let formatter = Calendar.current.isDateInToday(date) ? Self.todayFormatter : Self.olderFormatter
        return formatter.string(from: date)
    }

    private static let todayFormatter = promptFormatter("HH:mm")
    private static let olderFormatter = promptFormatter("MM-dd HH:mm")

    private static func promptFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = format
        return formatter
    }
}

/// Keep short sheets top-aligned; iOS 17 uses the reader's explicit scroll.
private struct UserPromptsInitialAnchor: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            content
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
                .defaultScrollAnchor(.top, for: .alignment)
        } else {
            content
        }
    }
}

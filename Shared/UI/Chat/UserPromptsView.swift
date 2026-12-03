import SwiftUI

/// Large sheet of real user prompts for the open session (Your prompts on mobile).
struct UserPromptsView: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let prompts: [RichMessage]
    /// The tapped row's terminal jump status, shown in place of its time.
    var status: TerminalPromptRowStatus? = nil
    /// Returns whether the sheet stays open (a terminal prompt is being located).
    var onSelect: ((RichMessage) -> Bool)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sessionTextScale) private var sessionTextScale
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
                    } else {
                        Button("action.dismiss", systemImage: "xmark") {
                            dismiss()
                        }
                        .labelStyle(.iconOnly)
                    }
                }
            }
        }
        .environment(\.sessionTextScale, sessionTextScale)
    }

    private func promptCard(index: Int, prompt: RichMessage) -> some View {
        HStack(alignment: .top, spacing: Space.md * interfaceScale) {
            Text("\(index + 1)")
                .interfaceFont(.caption.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .interfaceFrame(width: 28, height: 28)
                .background(Palette.warmSurface, in: Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Space.xs * interfaceScale) {
                if status?.seq == prompt.seq, let kind = status?.kind {
                    TerminalPromptStatusLabel(kind: kind)
                        .interfaceFont(.caption)
                } else if let stamp = timeLabel(for: prompt) {
                    Text(stamp)
                        .interfaceFont(.caption)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
                Text(prompt.text ?? "")
                    .sessionFont(.bubbleBody)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .interfaceFrame(maxWidth: .infinity, alignment: .leading)
            }

            Image(systemName: "chevron.right")
                .interfaceFont(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .interfacePadding(.top, 6)
                .accessibilityHidden(true)
        }
        .interfacePadding(Space.md)
        .background(
            Palette.assistantBubble,
            in: RoundedRectangle(cornerRadius: Radius.lg * interfaceScale, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: Radius.lg * interfaceScale, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        }
        .interfaceFrame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: Radius.lg * interfaceScale, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(promptAccessibilityLabel(index: index, prompt: prompt))
    }

    private func promptAccessibilityLabel(index: Int, prompt: RichMessage) -> Text {
        let body = prompt.text ?? ""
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

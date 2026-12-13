#!/usr/bin/env python3
"""Verify single-message hover-copy exclusivity on MacConversationTable.

Mounts the production MacConversationScroller, MacConversationTable,
MacMessageRowCell, SwiftUI fallback MessageBubbleView RowCell, ToolActivityView,
time separators, safe-area header/composer insets, and floating
ChatJumpToLatestButton in a background AppKit window without moving the user's
physical pointer. Verifies that scrolling, cell recycling, fade-in interruption,
tool rows, time separators, short right-aligned user bubbles, safe-area chrome,
floating buttons, and focus loss never show more than one copy icon.
"""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCES = [
    "Shared/UI/Design/InterfaceScale.swift", "Shared/UI/Design/Typography.swift",
    "Shared/UI/Design/SessionTextSize.swift", "Shared/UI/Design/Space.swift",
    "Shared/UI/Platform/PlatformSupport.swift", "Shared/UI/Platform/NativeOverlayScrollers.swift",
    "Shared/UI/Platform/MacSessionContextMenu.swift",
    "Shared/Core/Conversation/ChatHistoryPullState.swift",
    "Shared/Core/Conversation/ChatDiagramBlock.swift", "Shared/Core/Conversation/ChatFileReference.swift",
    "Shared/Core/Conversation/HostPasteAttachment.swift", "Shared/Core/Conversation/ChatImageReference.swift",
    "Shared/UI/Chat/ChatScrollView.swift", "Shared/UI/Chat/ChatMarkdown.swift",
    "Shared/Core/Conversation/MarkdownCJKNormalizer.swift",
    "Shared/Core/Conversation/MarkdownMathScanner.swift",
    "Shared/UI/Chat/ChatMathRenderer.swift",
    "Shared/UI/Chat/ChatMarkdownVisuals.swift",
    "Shared/UI/Chat/MacMarkdownTable.swift", "Shared/UI/Chat/MacConversationTable.swift",
    "Shared/UI/Chat/MacPathLinks.swift", "Shared/UI/Chat/MacConversationTextDocument.swift",
    "Shared/UI/Chat/SelectableAttributedText.swift",
    "Shared/UI/Chat/MessageBubbleView.swift", "Shared/UI/Chat/ToolActivityView.swift",
    "macOS/Design/MacMotion.swift",
    "scripts/mac-chat-reflow/Support.swift",
    "scripts/mac-chat-hover-copy/Probe.swift",
]

with tempfile.TemporaryDirectory(prefix="corral-mac-hover-copy-") as directory:
    executable = str(Path(directory) / "probe")
    subprocess.run(
        [
            "swiftc", "-swift-version", "6", "-default-isolation", "MainActor",
            "-parse-as-library", "-DCORRAL_REAL_MARKDOWN", "-DDEBUG",
            *[str(ROOT / path) for path in SOURCES], "-o", executable,
        ],
        check=True,
    )
    subprocess.run([executable], check=True)

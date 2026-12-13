#!/usr/bin/env python3
"""Mount the production Mac conversation table and verify that tool activity rows
share the leading edge of native message text.

Synthetic fixtures only; no pointer input, preferences or user history.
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
    "Shared/UI/Chat/MacPathLinks.swift", "Shared/UI/Chat/MacConversationTextDocument.swift", "Shared/UI/Chat/SelectableAttributedText.swift",
    "Shared/UI/Chat/MessageBubbleView.swift", "Shared/UI/Chat/ToolActivityView.swift", "macOS/Design/MacMotion.swift",
    "scripts/mac-chat-reflow/Support.swift",
    "scripts/mac-chat-alignment/Probe.swift",
]
with tempfile.TemporaryDirectory(prefix="corral-mac-chat-alignment-") as directory:
    executable = str(Path(directory) / "probe")
    subprocess.run(["swiftc", "-swift-version", "6", "-default-isolation", "MainActor",
                    "-parse-as-library", "-DCORRAL_REAL_MARKDOWN", "-DDEBUG",
                    *[str(ROOT / path) for path in SOURCES], "-o", executable], check=True)
    subprocess.run([executable], check=True)

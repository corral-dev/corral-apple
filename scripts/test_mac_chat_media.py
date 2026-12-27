#!/usr/bin/env python3
"""Compile and run the REAL production ChatImageLoader, ChatImageAttachment,
ChatImageStateMachine, ChatMarkdown, and MacConversationTextDocument pipeline.

Zero stubs for ChatImageLoader or ChatImageAttachment, zero seedDebugPreview
shortcuts: every scenario drives real async fetching, disk caching,
renderedCache invalidation, and Mac NSTextStorage attachment replacement.
"""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCES = [
    "Shared/Core/Conversation/ChatImageReference.swift",
    "Shared/Core/Conversation/ChatImageStateMachine.swift",
    "Shared/Core/Conversation/ChatDiagramBlock.swift",
    "Shared/Core/Conversation/MarkdownCJKNormalizer.swift",
    "Shared/Core/Conversation/MarkdownMathScanner.swift",
    "Shared/UI/Design/InterfaceScale.swift",
    "Shared/UI/Design/Typography.swift",
    "Shared/UI/Design/SessionTextSize.swift",
    "Shared/UI/Design/Space.swift",
    "Shared/UI/Platform/PlatformSupport.swift",
    "Shared/UI/Platform/MacSessionContextMenu.swift",
    "Shared/UI/Chat/ChatScreen.swift",
    "Shared/UI/Chat/ChatMathRenderer.swift",
    "Shared/UI/Chat/ChatMarkdown.swift",
    "Shared/UI/Chat/ChatMarkdownVisuals.swift",
    "Shared/UI/Chat/AnimatedImageView.swift",
    "Shared/UI/Chat/MacMarkdownTable.swift",
    "Shared/UI/Chat/MacPathLinks.swift",
    "Shared/UI/Chat/ChatImageAttachment.swift",
    "Shared/UI/Chat/ChatImageLoader.swift",
    "Shared/UI/Chat/MacConversationTextDocument.swift",
    "Shared/UI/Chat/SelectableAttributedText.swift",
    "scripts/mac-chat-reflow/Support.swift",
    "scripts/mac-chat-media/Probe.swift",
]

with tempfile.TemporaryDirectory(prefix="corral-mac-chat-media-") as directory:
    executable = str(Path(directory) / "probe")
    subprocess.run(
        [
            "swiftc",
            "-swift-version", "6",
            "-default-isolation", "MainActor",
            "-parse-as-library",
            "-DCORRAL_REAL_MARKDOWN",
            *[str(ROOT / path) for path in SOURCES],
            "-o", executable,
        ],
        check=True,
    )
    subprocess.run([executable], check=True)

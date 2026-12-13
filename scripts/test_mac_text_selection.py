#!/usr/bin/env python3
"""Exercise production AppKit text networks without driving pointer/keyboard UI."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="corral-mac-text-selection-") as directory:
    executable = str(Path(directory) / "probe")
    subprocess.run([
        "swiftc", "-O", "-swift-version", "6", "-default-isolation", "MainActor", "-parse-as-library",
        "-DCORRAL_REAL_MARKDOWN",
        str(ROOT / "Shared/UI/Design/InterfaceScale.swift"),
        str(ROOT / "Shared/UI/Design/Space.swift"),
        str(ROOT / "Shared/UI/Platform/PlatformSupport.swift"),
        str(ROOT / "Shared/UI/Platform/MacSessionContextMenu.swift"),
        str(ROOT / "Shared/Core/Conversation/ChatDiagramBlock.swift"),
        str(ROOT / "Shared/UI/Chat/ChatMarkdown.swift"),
        str(ROOT / "Shared/Core/Conversation/MarkdownCJKNormalizer.swift"),
        str(ROOT / "Shared/Core/Conversation/MarkdownMathScanner.swift"),
        str(ROOT / "Shared/UI/Chat/ChatMathRenderer.swift"),
        str(ROOT / "Shared/UI/Chat/ChatMarkdownVisuals.swift"),
        str(ROOT / "Shared/UI/Chat/MacMarkdownTable.swift"),
        str(ROOT / "Shared/UI/Chat/MacPathLinks.swift"),
        str(ROOT / "Shared/UI/Chat/MacConversationTextDocument.swift"),
        str(ROOT / "scripts/mac-lifecycle/TextSelectionProbe.swift"), "-o", executable,
    ], check=True)
    subprocess.run([executable], check=True)

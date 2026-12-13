#!/usr/bin/env python3
"""Exercise production prompt-scroll layouts without touching user sessions.

This uses AppKit view geometry; it does not prove WindowServer pixels or iOS
behavior. The mobile sheet is mounted using its SwiftUI macOS compilation path.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCES = [
    "Shared/Core/Conversation/UserPromptActions.swift",
    "Shared/UI/Design/InterfaceScale.swift",
    "Shared/UI/Design/Space.swift",
    "Shared/UI/Platform/NativeOverlayScrollers.swift",
    "Shared/UI/Platform/MacSessionContextMenu.swift",
    "Shared/UI/Chat/UserPromptsView.swift",
    "macOS/Workspace/MacSessionPresentationPreferences.swift",
    "macOS/Panes/MacPromptsCard.swift",
    "scripts/mac-prompts-scroll/Probe.swift",
]

with tempfile.TemporaryDirectory(prefix="corral-prompts-scroll-") as directory:
    executable = str(Path(directory) / "probe")
    subprocess.run([
        "swiftc", "-swift-version", "6", "-default-isolation", "MainActor",
        "-parse-as-library", *[str(ROOT / path) for path in SOURCES], "-o", executable,
    ], check=True)
    subprocess.run([executable, *sys.argv[1:]], check=True)

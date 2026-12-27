#!/usr/bin/env python3
"""Native production composer regression; no user sessions or pointer input."""
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCES = [
    "Shared/UI/Composer/ComposerBar.swift", "Shared/UI/Composer/ComposerModelPickerPopover.swift",
    "Shared/UI/Composer/MacComposerTextView.swift",
    "Shared/UI/Composer/VoiceInputMeter.swift", "Shared/Core/Plugins/VoiceInputPlugin.swift",
    "Shared/Core/Conversation/ComposerVoiceSessionCoordinator.swift",
    "Shared/Core/Plugins/AccountPlugin.swift",
    "Shared/UI/Composer/ImageAttachmentEncoder.swift",
    "Shared/Core/Conversation/ChatFileReference.swift",
    "Shared/UI/Composer/DraftImagePreview.swift", "Shared/UI/Composer/DraftImageInspection.swift", "Shared/UI/Design/Space.swift",
    "Shared/UI/Design/InterfaceScale.swift", "Shared/UI/Design/SessionTextSize.swift",
    "Shared/UI/Design/Typography.swift", "Shared/UI/Design/PressableButtonStyle.swift",
    "Shared/UI/Platform/PlatformSupport.swift", "Shared/UI/Platform/MacSessionContextMenu.swift",
    "Shared/Core/Conversation/ChatComposerPolicy.swift",
    "Shared/Core/Conversation/MarkdownMathScanner.swift", "Shared/UI/Chat/ChatMathRenderer.swift",
    "Shared/Core/Conversation/ComposerCompletions.swift", "Shared/Core/Models/RemoteDecoding.swift",
    "Shared/Core/Conversation/ComposerHistory.swift", "Shared/UI/Chat/MacPathLinks.swift",
    "Shared/UI/Chat/ChatMarkdownVisuals.swift", "Shared/UI/Chat/MacConversationTextDocument.swift",
    "Shared/UI/Platform/MacComposerInputAnchor.swift",
    "macOS/Panes/MacPaneInteraction.swift", "scripts/mac-composer/PaneInteractionProbe.swift",
    "scripts/mac-composer/Support.swift", "scripts/mac-composer/ModelGeometryProbe.swift",
    "scripts/mac-composer/Probe.swift",
]
def compile_probe(executable: str) -> None:
    subprocess.run(["swiftc", "-swift-version", "6", "-default-isolation", "MainActor", "-parse-as-library",
                    *[str(ROOT / path) for path in SOURCES], "-o", executable], check=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="corral-mac-composer-") as directory:
        executable = str(Path(directory) / "probe")
        compile_probe(executable)
        subprocess.run([executable, *sys.argv[1:]], check=True)

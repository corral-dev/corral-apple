#!/usr/bin/env python3
"""Check the production terminal fitting policy against AppKit font metrics."""

from __future__ import annotations

import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def main() -> None:
    source = (ROOT / "macOS/Terminal/TerminalEmulatorView.swift").read_text(encoding="utf-8")
    start = source.index("enum TerminalAppearance {")
    end = source.index("    /// Pane background", start)
    probe = '''import AppKit
import CoreText
struct TerminalGrid { let cols: Int; let rows: Int }
''' + source[start:end] + '''}
let base = TerminalAppearance.scaledBaseSize(interfaceScale: 1)
let cols = TerminalAppearance.minimumColumns
for scale: CGFloat in [1, 2] {
    let roomy = TerminalAppearance.fittingMinimumSize(for: base, usableWidth: 400, scale: scale)
    precondition(roomy == 11, "A roomy pane should keep the proportional floor")
    let narrowWidth: CGFloat = 240
    let narrow = TerminalAppearance.fittingMinimumSize(for: base, usableWidth: narrowWidth, scale: scale)
    let cell = TerminalAppearance.cellSize(fontSize: narrow, scale: scale)
    precondition(narrow < roomy && narrow >= 9, "A narrow pane should retain the legibility limit")
    precondition(CGFloat(cols) * cell.width <= narrowWidth, "A minimum grid should fit without cropping")
    let impossible = TerminalAppearance.fittingMinimumSize(for: base, usableWidth: 100, scale: scale)
    precondition(impossible == 9, "Do not shrink below the legibility limit")
}
print("Terminal fitting preserves the 40-column grid at 1x and 2x")
'''
    with tempfile.TemporaryDirectory(prefix="corral-terminal-fit-") as temporary:
        path = Path(temporary) / "main.swift"
        path.write_text(probe, encoding="utf-8")
        subprocess.run(["swift", str(path)], check=True)


if __name__ == "__main__":
    main()

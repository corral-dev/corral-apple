#!/usr/bin/env python3
"""Pixel regression for the production composer; does not use the pointer.

Run with: uv run --with pillow python scripts/test_mac_composer_model_geometry.py
"""
import json
import os
import selectors
import subprocess
import sys
import tempfile
from pathlib import Path

from PIL import Image
from test_mac_composer import compile_probe

WINSHOT = Path.home() / ".config/agentsync/skills/macos-window-screenshot/scripts/winshot.py"


def measure(path: Path) -> dict:
    image = Image.open(path).convert("RGB")
    width, height = image.size
    pixels = image.load()
    plus, label = [], []
    for y in range(int(height * 0.65), int(height * 0.98)):
        for x in range(width):
            r, g, b = pixels[x, y]
            if x < width * 0.23 and min(r, g, b) > 190:
                plus.append((x, y))
            if r > 150 and r > 1.8 * g and r > 1.8 * b:
                label.append((x, y))

    def box(points: list) -> tuple:
        if len(points) < 30:
            raise AssertionError(f"Missing rendered composer glyphs in {path}: {len(points)} pixels")
        xs, ys = zip(*points)
        return min(xs), min(ys), max(xs), max(ys)

    icon, text = box(plus), box(label)
    icon_height = icon[3] - icon[1] + 1
    text_height = text[3] - text[1] + 1
    ratio = text_height / icon_height
    center_delta = abs((text[1] + text[3] - icon[1] - icon[3]) / 2)
    # A text face shares neither the optical metrics nor the width of an SF
    # Symbol. The previous equal-pixel-height oracle accepted oversized labels.
    if not 0.48 <= ratio <= 0.85 or center_delta > max(3, icon_height * 0.12):
        raise AssertionError(
            f"Model label is oversized or misaligned: plus={icon} text={text} "
            f"height ratio={ratio:.3f} center delta={center_delta:.1f}px"
        )
    return {"plus": icon, "text": text, "height_ratio": round(ratio, 3), "center_delta": center_delta}


def window_capture(executable: Path, interactive: bool, scale: float, output: Path) -> None:
    title = f"Corral model geometry {os.getpid()}"
    env = os.environ | {
        "CORRAL_MODEL_MENU": "1" if interactive else "0",
        "CORRAL_MODEL_SCALE": str(scale),
        "CORRAL_MODEL_WINDOW_TITLE": title,
    }
    process = subprocess.Popen([str(executable), "--model-geometry"], env=env,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    try:
        if process.stdout is None:
            raise RuntimeError("Composer probe has no output stream")
        with selectors.DefaultSelector() as selector:
            selector.register(process.stdout, selectors.EVENT_READ)
            while True:
                if not selector.select(timeout=30):
                    raise AssertionError("Composer probe did not open its window")
                line = process.stdout.readline()
                if not line:
                    raise AssertionError("Composer probe exited before its window opened")
                if "MODEL_WINDOW_READY" in line:
                    break
        listing = subprocess.run([sys.executable, str(WINSHOT), "list", "--include-overlays",
                                  "--app", "probe", "--json"], check=True, capture_output=True, text=True)
        windows = [window for window in json.loads(listing.stdout) if window["title"] == title]
        if len(windows) != 1:
            raise AssertionError(f"Expected one probe window, found {len(windows)}")
        subprocess.run([sys.executable, str(WINSHOT), "capture", "--wake", "--window-id",
                        str(windows[0]["window_id"]), "--preserve-pixels", "--json", "-o", str(output)],
                       check=True, capture_output=True, text=True)
    finally:
        process.terminate()
        process.wait(timeout=10)


def main() -> None:
    if len(sys.argv) == 3 and sys.argv[1] == "--check-image":
        print(json.dumps(measure(Path(sys.argv[2]))))
        return
    with tempfile.TemporaryDirectory(prefix="corral-composer-model-") as directory:
        root = Path(directory)
        executable = root / "probe"
        compile_probe(str(executable))
        for interactive in (False, True):
            for scale in (1.0, 1.5):
                image = root / f"{'menu' if interactive else 'static'}-{scale}.png"
                window_capture(executable, interactive, scale, image)
                print(f"PASS {'menu' if interactive else 'static'} scale={scale}: {measure(image)}", flush=True)


if __name__ == "__main__":
    main()

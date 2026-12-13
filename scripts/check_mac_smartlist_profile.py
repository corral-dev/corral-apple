#!/usr/bin/env python3
"""Check native -CorralInspectSmartList runs; never infer display FPS from these samples."""
import argparse
import json
from pathlib import Path
from statistics import median


def check(path):
    samples = json.loads(path.read_text())["samples"]
    failures = []
    for phase, count, metric in (
        ("down", 1, "mainStallTotalMs"), ("up", 1, "mainStallTotalMs"),
        ("collapse", 3, "rowsMs"), ("expand", 3, "rowsMs"),
        ("cold", 2, "realizedContentMs"), ("warm", 4, "realizedContentMs"),
        ("rapid-cold-burst", 1, "realizedContentMs"),
    ):
        rows = [row for row in samples if row["phase"] == phase]
        if len(rows) != count:
            failures.append(f"{phase}: expected {count} samples, got {len(rows)}")
            continue
        values = [row[metric] for row in rows]
        print(f"{phase}: {metric} median {median(values):.1f}, max {max(values):.1f}")
        for row in rows:
            if metric != "mainStallTotalMs" and row[metric] <= 0:
                failures.append(f"{phase}: no native completion")
            if phase in ("down", "up") and row["travel"] * (1 if phase == "down" else -1) <= 0:
                failures.append(f"{phase}: list did not move")
            if phase in ("collapse", "expand") and row["rowsChanged"] * (1 if phase == "expand" else -1) <= 0:
                failures.append(f"{phase}: no corresponding native row change")
            if phase in ("cold", "warm") and not 0 <= row["sidebarHighlightMs"] <= row[metric]:
                failures.append(f"{phase}: native selection did not precede realized content")
            if phase == "rapid-cold-burst" and not row["skippedIntermediateColdMount"]:
                failures.append("rapid selection mounted the obsolete pane")
        if phase in ("expand", "collapse", "warm"):
            # Allow a live feed refresh, but catch per-section reprojection on unchanged input.
            builds = median(row["smartBuilds"] for row in rows)
            if builds > 1:
                failures.append(f"{phase}: repeated smart projections (median {builds})")
    return failures


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report", type=Path, nargs="+")
    errors = []
    for report in parser.parse_args().report:
        print(report)
        errors.extend(check(report))
    if errors:
        raise SystemExit("\n".join(errors))

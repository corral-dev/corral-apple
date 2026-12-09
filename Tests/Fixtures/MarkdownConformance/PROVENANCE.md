# Markdown conformance fixtures

Published specification data, vendored unmodified where a canonical file exists and
generated with the specification's own extractor where it does not. Nothing here is
hand-written or synthesized.

## CommonMark 0.31.2

| Field | Value |
|---|---|
| Dialect / version | CommonMark 0.31.2 (2024-01-28) |
| Source | <https://spec.commonmark.org/0.31.2/spec.json> |
| File | `commonmark-0.31.2.json` (652 examples) |
| License | [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) |
| Attribution | CommonMark Spec by John MacFarlane |
| SHA-256 | `d431b29d97b6f73e69d547109cf5081578fac931e72afe95639ebe766c1b2a20` |

The file is the official JSON download, byte for byte. The `html` field is retained
for provenance and is **not** compared (see [Checks](#checks)).

## GFM 0.29-gfm

| Field | Value |
|---|---|
| Dialect / version | GitHub Flavored Markdown 0.29-gfm (spec.txt `version: 0.29`, 2019-04-06) |
| Source | `github/cmark-gfm` commit `27d942c8b0a62d192f616e5bf3578f4b6a89e180`, `test/spec.txt` |
| Extractor | the same commit's `test/spec_tests.py` `get_tests()` algorithm, ported verbatim |
| File | `gfm-0.29-gfm.json` (672 examples, 2 flagged `disabled`) |
| License | [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) |
| Attribution | GitHub Flavored Markdown Spec, based on the CommonMark Spec by John MacFarlane |
| SHA-256 | `1cbdc145d0669ce6312f8d79eb8068a7b55474ab330645a34060170838519e7f` |

GitHub never published a GFM JSON file. The specification's own runner
(`python3 test/spec_tests.py --dump-tests`) is the canonical way to obtain one; it
requires a compiled `cmark-gfm` binary, so the extraction function is ported instead
of shelling out. The only deviation: `disabled` examples (the two published task-list
cases) are kept and flagged rather than dropped, because the checks here are
byte/partition based and do not need an HTML renderer.

## Checks

Supported and enforced over **all 1,324 examples**
(`Tests/NeatMarkCoreTests/ConformanceFixtureTests.swift`):

- `utf8-byte-identity` — the block partition reassembles the exact source bytes.
- `block-partition` — contiguous, non-overlapping block ranges covering the whole document.
- `line-index` — physical line records whose UTF-16 and UTF-8 starts rejoin the source.
- `coordinates` — UTF-8 column ↔ UTF-16 offset round trip cross-checked against an
  independent scalar walk.
- `edit-reversal` — the same invariants after deterministic edits and after their reversal,
  including a full value-tree comparison against the pre-edit state.
- CRLF rewrite of every 13th example, to cover terminator fidelity on real content.

Explicitly **unsupported** (recorded in `manifest.json` → `checksUnsupported` and asserted
by the test suite):

- semantic HTML rendering conformance — the core stores source ranges and spans and
  produces no HTML, so the published `html` field is never compared. A source round trip
  proves byte identity only and must not be reported as HTML conformance.
- inline/block classification against the specification's element type — no AST-to-HTML
  projection exists in the core.

## Refreshing

```bash
python3 tools/bench/scripts/vendor_conformance_fixtures.py --verify    # offline checksum check
python3 tools/bench/scripts/vendor_conformance_fixtures.py --refresh   # re-download and regenerate
```

`--refresh` rewrites the fixtures and `manifest.json`; commit both together. The GFM
source is pinned to a commit, not `master`, so regeneration is deterministic.

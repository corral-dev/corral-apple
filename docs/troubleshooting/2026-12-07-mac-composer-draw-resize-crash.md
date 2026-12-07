# Mac `NSTextView` draw-time resize crash (`_postWindowNeedsUpdateConstraints`)

## Symptom

`Corral.app` on macOS crashes on the main thread with `EXC_BREAKPOINT (SIGTRAP)` inside `+[NSApplication _crashOnException:]`, triggered by `NSInternalInconsistencyException` in `-[NSWindow(NSDisplayCycle) _postWindowNeedsUpdateConstraints]`:

```text
-[NSWindow(NSDisplayCycle) _postWindowNeedsUpdateConstraints]
...
SwiftUI.NSHostingView.setNeedsUpdate()
SwiftUI.AppKitPlatformViewHost._layoutMetricsInvalidatedForHostedView()
-[_NSConstraintBasedLayoutHostingView constraintsDidChangeInEngine:]
-[NSView(NSConstraintBasedLayoutInternal) _updateSimpleAutoresizingConstraintsInPlace:forAutoresizingMask:]
NSViewUpdateConstraintsForFrameChange
-[NSView setFrameSize:]
-[NSTextView setFrameSize:]
ComposerNSTextView.setFrameSize(_:)
-[NSLayoutManager(NSPrivate) _resizeTextViewForTextContainer:]
_NSFastFillAllLayoutHolesForGlyphRange
-[NSTextView drawRect:]
ComposerNSTextView.draw(_:)
```

## Root cause

`ComposerNSTextView` (and capped `MacMessageTextView` inside `FadingTextScrollView`) was configured with `isVerticallyResizable = true` and `autoresizingMask = [.width]` while hosted inside a SwiftUI `NSViewRepresentable` (`_NSConstraintBasedLayoutHostingView`).

When `draw(_:)` ran with unlaid-out glyphs (layout holes after text, font, or width updates), TextKit 1's `NSLayoutManager` filled those holes synchronously during `-[NSTextView drawRect:]` and called `_resizeTextViewForTextContainer:` → `setFrameSize(_:)`. Because `translatesAutoresizingMaskIntoConstraints` was `true` with `.width` autoresizing, AppKit mutated the synthesized autoresizing constraints in the hosting `NSISEngine` (`constraintsDidChangeInEngine:`), which caused SwiftUI's `AppKitPlatformViewHost` to call `NSHostingView.setNeedsUpdate()` → `_postWindowNeedsUpdateConstraints` during the display phase of `NSDisplayCycle`.

Additionally, `ComposerNSTextView.setFrameSize(_:)` synchronously invoked `onHeightChange?()` → `scrollView.invalidateIntrinsicContentSize()`, which could invalidate constraints during a layout pass.

## Fix

1. **`apple/Shared/UI/Composer/MacComposerTextView.swift`**:
   - Set `isVerticallyResizable = false`, `isHorizontallyResizable = false`, and `autoresizingMask = []` on `ComposerNSTextView`; `ComposerScrollView` owns document frame sizing explicitly via `syncDocumentFrame()`.
   - Guard `ComposerNSTextView.setFrameSize(_:)` with an `isDrawing` flag set around `draw(_:)` so drawing can never re-enter frame mutation.
   - Sync the document frame eagerly on text/IME/font/SwiftUI updates and in `ComposerScrollView.layout()`, and defer `invalidateIntrinsicContentSize()` to `DispatchQueue.main.async` whenever triggered during `layout()`.
2. **`apple/Shared/UI/Chat/SelectableAttributedText.swift`**:
   - Apply the same invariant to capped `MacMessageTextView` + `FadingTextScrollView`: `isVerticallyResizable = false`, `autoresizingMask = []`, explicit document sizing in `FadingTextScrollView.layout()`, and an `isDrawing` guard on `MacMessageTextView.setFrameSize(_:)`.

## Prevention

Never leave `isVerticallyResizable = true` or non-empty `autoresizingMask` on an `NSTextView` hosted inside a SwiftUI `NSViewRepresentable` scroll view. Always size the document view explicitly in the enclosing `NSScrollView.layout()` / text-change callbacks, and never mutate view frames or call `invalidateIntrinsicContentSize()` synchronously from `draw(_:)` or `layout()`.

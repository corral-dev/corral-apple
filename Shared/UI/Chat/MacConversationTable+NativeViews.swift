#if os(macOS)
import AppKit
import SwiftUI

extension MacConversationTable {
    // MARK: - Native views

    final class ConversationScrollView: NSScrollView {
        weak var coordinator: Coordinator?
        private var hoverTrackingArea: NSTrackingArea?

        override func menu(for event: NSEvent) -> NSMenu? { paneSessionContextMenu() }

        override func updateTrackingAreas() {
            if inLiveResize { return }
            super.updateTrackingAreas()
            if hoverTrackingArea == nil {
                let area = NSTrackingArea(
                    rect: .zero,
                    options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                    owner: self,
                    userInfo: nil
                )
                addTrackingArea(area)
                hoverTrackingArea = area
            }
        }

        override func mouseEntered(with event: NSEvent) {
            super.mouseEntered(with: event)
            coordinator?.pointerDidMove()
        }

        override func mouseMoved(with event: NSEvent) {
            super.mouseMoved(with: event)
            coordinator?.pointerDidMove()
        }

        override func mouseExited(with event: NSEvent) {
            super.mouseExited(with: event)
            coordinator?.pointerDidExit()
        }

        /// Wheel and trackpad scrolling belong to the reader. Discrete mouse
        /// wheels have no phase, so each event counts as one reading step.
        override func scrollWheel(with event: NSEvent) {
            #if DEBUG
            MacConversationTableCounters.wheelEvents &+= 1
            #endif
            coordinator?.readerScrollWillChange(phase: event.phase, momentum: event.momentumPhase)
            super.scrollWheel(with: event)
            coordinator?.readerScrollDidChange(phase: event.phase, momentum: event.momentumPhase)
        }
    }

    final class ConversationTableView: NSTableView {
        weak var coordinator: Coordinator?

        override func menu(for event: NSEvent) -> NSMenu? { paneSessionContextMenu() }

        /// Width or style changes re-measure before the rows are tiled, so a
        /// row is never drawn at a height measured for another geometry.
        override func layout() {
            coordinator?.tableWillLayout()
            #if DEBUG
            let w1Start = DispatchTime.now().uptimeNanoseconds
            #endif
            super.layout()
            #if DEBUG
            Coordinator.w1NoteLayoutPass((Double(DispatchTime.now().uptimeNanoseconds - w1Start) / 1_000_000))
            #endif
            coordinator?.tableDidLayout()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            coordinator?.tableDidMoveToWindow()
        }

        override func viewDidHide() {
            super.viewDidHide()
            coordinator?.pointerDidExit()
        }

        override func viewDidUnhide() {
            super.viewDidUnhide()
            coordinator?.tableDidUnhide()
        }
    }

    /// Single-source geometry shared by direct row measurement and pure-AppKit
    /// message cell layout so height measurement and drawing never drift.
    @MainActor
    struct NativeMessageGeometry {
        let separatorFrame: NSRect
        let bubbleFrame: NSRect
        let textFrame: NSRect
        let copyFrame: NSRect
        let copyUsesOverlayPill: Bool
        let hasBubble: Bool
        let cornerRadius: CGFloat
        let tailRadius: CGFloat
        let separatorFont: NSFont
        let totalHeight: CGFloat
        let computedCellWidth: CGFloat
        let effectiveRowWidth: CGFloat

        static func effectiveRowWidth(for cellWidth: CGFloat, interfaceScale: CGFloat) -> CGFloat {
            let s = max(interfaceScale, 0.5)
            let readableCap = ChatLayout.readableWidth.map { $0 * s + 2 * Space.base }
            return min(cellWidth, readableCap ?? cellWidth)
        }

        func translated(forCellWidth targetCellWidth: CGFloat) -> Self {
            let dx = floor((targetCellWidth - effectiveRowWidth) / 2) - floor((computedCellWidth - effectiveRowWidth) / 2)
            guard abs(dx) > 0.01 else { return self }
            return NativeMessageGeometry(
                separatorFrame: separatorFrame.isEmpty ? separatorFrame : separatorFrame.offsetBy(dx: dx, dy: 0),
                bubbleFrame: bubbleFrame.isEmpty ? bubbleFrame : bubbleFrame.offsetBy(dx: dx, dy: 0),
                textFrame: textFrame.offsetBy(dx: dx, dy: 0),
                copyFrame: copyFrame.isEmpty ? copyFrame : copyFrame.offsetBy(dx: dx, dy: 0),
                copyUsesOverlayPill: copyUsesOverlayPill,
                hasBubble: hasBubble,
                cornerRadius: cornerRadius,
                tailRadius: tailRadius,
                separatorFont: separatorFont,
                totalHeight: totalHeight,
                computedCellWidth: targetCellWidth,
                effectiveRowWidth: effectiveRowWidth
            )
        }

        static func compute(
            cellWidth: CGFloat,
            descriptor: MacNativeMessageDescriptor,
            isFirst: Bool,
            interfaceScale: CGFloat,
            sessionTextScale: CGFloat,
            document: MacConversationTextDocument,
            commitContainerWidth: Bool = false
        ) -> Self {
            let s = max(interfaceScale, 0.5)
            let effectiveRowWidth = Self.effectiveRowWidth(for: cellWidth, interfaceScale: interfaceScale)
            let colX = floor((cellWidth - effectiveRowWidth) / 2) + Space.base
            let colW = max(1, effectiveRowWidth - 2 * Space.base)
            let topY = (isFirst ? 0 : Space.xs * s) + descriptor.gap * s

            let sepPointSize = NSFont.preferredFont(forTextStyle: .subheadline).pointSize * s
            let sepFont = NSFont.systemFont(ofSize: sepPointSize)
            let sepFrame: NSRect
            let contentTop: CGFloat
            if descriptor.separatorLabel != nil {
                let sepLineH = ceil(sepFont.ascender - sepFont.descender + sepFont.leading)
                let sepPadV = Space.sm * s
                sepFrame = NSRect(x: colX, y: topY + sepPadV, width: colW, height: sepLineH)
                contentTop = topY + ceil(sepLineH + 2 * sepPadV)
            } else {
                sepFrame = .zero
                contentTop = topY
            }

            let hasCopy = descriptor.copySource.map { !$0.allSatisfy(\.isWhitespace) } ?? false
            let copySize = TouchTarget.iconVisual * s
            let copyGap = Space.sm * s
            // User bubbles keep their open-left copy slot inside their existing Space.xxl
            // leading indent; assistant messages reclaim the full right-hand gutter.
            let copyReserved = (descriptor.isUser && hasCopy) ? (copySize + copyGap) : 0

            let hasBubble = descriptor.isUser || ChatLayout.assistantUsesBubble
            let hPad = hasBubble ? Space.base * s : 0
            let vPad = hasBubble ? (Space.md * s) : (Space.xs * s)
            let userLead = descriptor.isUser
                ? (hasCopy ? max(0, Space.xxl - TouchTarget.iconVisual - Space.sm) : Space.xxl) * s
                : 0
            let maxTextW = max(1, colW - userLead - copyReserved - 2 * hPad)

            let bodyFont = Typography.sessionUIFont(.bubbleBody, scale: sessionTextScale * s)
            let fallbackH = ceil(bodyFont.ascender - bodyFont.descender + bodyFont.leading)
            let textSize = document.size(
                for: descriptor.seq,
                proposalWidth: maxTextW,
                font: bodyFont,
                hugWidth: descriptor.isUser,
                commitContainerWidth: commitContainerWidth
            ) ?? CGSize(width: maxTextW, height: fallbackH)

            let bubbleFrame: NSRect
            let textFrame: NSRect
            let copyFrame: NSRect
            let copyUsesOverlayPill: Bool
            if descriptor.isUser {
                let textW = min(maxTextW, textSize.width)
                let bubbleW = textW + 2 * hPad
                let bubbleH = textSize.height + 2 * vPad
                let bubbleX = colX + colW - bubbleW
                bubbleFrame = NSRect(x: bubbleX, y: contentTop, width: bubbleW, height: bubbleH)
                textFrame = NSRect(x: bubbleX + hPad, y: contentTop + vPad, width: textW, height: textSize.height)
                copyFrame = hasCopy
                    ? NSRect(x: bubbleX - copyGap - copySize, y: bubbleFrame.maxY - copySize, width: copySize, height: copySize)
                    : .zero
                copyUsesOverlayPill = false
            } else {
                let textW = maxTextW
                let bubbleW = textW + 2 * hPad
                let bubbleH = textSize.height + 2 * vPad
                let bubbleX = colX
                bubbleFrame = NSRect(x: bubbleX, y: contentTop, width: bubbleW, height: bubbleH)
                textFrame = NSRect(x: bubbleX + hPad, y: contentTop + vPad, width: textW, height: textSize.height)
                if hasCopy {
                    let inlineGap: CGFloat = 2 * s
                    let anchor = document.trailingCopyAnchor(
                        for: descriptor.seq,
                        proposalWidth: maxTextW,
                        font: bodyFont,
                        hugWidth: false,
                        commitContainerWidth: commitContainerWidth
                    )
                    if let anchor, !anchor.forcesCornerOverlay,
                       ceil(anchor.lastLineUsedMaxX) + inlineGap + copySize <= textW + 0.5 {
                        let rawX = textFrame.minX + ceil(anchor.lastLineUsedMaxX) + inlineGap
                        let rawY = textFrame.minY + anchor.lastLineMidY - copySize * 0.5
                        let clampedY = min(
                            max(rawY, bubbleFrame.minY),
                            max(bubbleFrame.minY, bubbleFrame.maxY - copySize)
                        )
                        copyFrame = NSRect(x: round(rawX), y: round(clampedY), width: copySize, height: copySize)
                        copyUsesOverlayPill = false
                    } else {
                        let inset = ((anchor?.forcesCornerOverlay == true) ? Space.xs : 2) * s
                        let pillX = max(bubbleFrame.minX, bubbleFrame.maxX - copySize - inset)
                        let pillY = max(bubbleFrame.minY, bubbleFrame.maxY - copySize - inset)
                        copyFrame = NSRect(x: round(pillX), y: round(pillY), width: copySize, height: copySize)
                        copyUsesOverlayPill = true
                    }
                } else {
                    copyFrame = .zero
                    copyUsesOverlayPill = false
                }
            }

            return Self(
                separatorFrame: sepFrame,
                bubbleFrame: bubbleFrame,
                textFrame: textFrame,
                copyFrame: copyFrame,
                copyUsesOverlayPill: copyUsesOverlayPill,
                hasBubble: hasBubble,
                cornerRadius: Radius.bubble * s,
                tailRadius: (descriptor.isUser ? Radius.bubbleTail : Radius.bubble) * s,
                separatorFont: sepFont,
                totalHeight: ceil(max(bubbleFrame.maxY, 1)),
                computedCellWidth: cellWidth,
                effectiveRowWidth: effectiveRowWidth
            )
        }
    }

    /// Lightweight flipped GPU `CAShapeLayer` backdrop painting the user
    /// bubble's asymmetric continuous corners with zero CPU bitmap rasterization.
    final class BubbleBackdropView: NSView {
        var fillColor: NSColor = NSColor(Palette.userBubble) {
            didSet {
                if oldValue != fillColor { updateShapeLayerColor() }
            }
        }
        private static let userBorderColor = NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [
                .darkAqua, .vibrantDark,
                .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark,
            ]) != nil
            return isDark
                ? NSColor(srgbRed: 0.863, green: 0.941, blue: 0.910, alpha: 0.11)
                : NSColor(srgbRed: 0.082, green: 0.137, blue: 0.118, alpha: 0.07)
        }
        var cornerRadius: CGFloat = Radius.bubble {
            didSet {
                if oldValue != cornerRadius { lastPathKey = nil; needsLayout = true }
            }
        }
        var tailRadius: CGFloat = Radius.bubbleTail {
            didSet {
                if oldValue != tailRadius { lastPathKey = nil; needsLayout = true }
            }
        }

        private struct PathKey: Equatable {
            let widthBits: UInt64
            let heightBits: UInt64
            let cornerBits: UInt64
            let tailBits: UInt64
        }
        private var lastPathKey: PathKey?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layerContentsRedrawPolicy = .never
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func makeBackingLayer() -> CALayer {
            let shape = CAShapeLayer()
            shape.lineWidth = 0.5
            shape.actions = [
                "path": NSNull(),
                "fillColor": NSNull(),
                "strokeColor": NSNull(),
                "bounds": NSNull(),
                "position": NSNull(),
            ]
            return shape
        }

        override var isFlipped: Bool { true }

        override func layout() {
            super.layout()
            updateShapeLayerGeometry()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateShapeLayerColor()
        }

        private func updateShapeLayerColor() {
            guard let shape = layer as? CAShapeLayer else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                shape.fillColor = fillColor.cgColor
                shape.strokeColor = Self.userBorderColor.cgColor
            }
            CATransaction.commit()
        }

        private func updateShapeLayerGeometry() {
            guard let shape = layer as? CAShapeLayer else { return }
            guard bounds.width > 0, bounds.height > 0 else {
                if lastPathKey != nil {
                    lastPathKey = nil
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    shape.path = nil
                    CATransaction.commit()
                }
                return
            }
            let key = PathKey(
                widthBits: Double(bounds.width).bitPattern,
                heightBits: Double(bounds.height).bitPattern,
                cornerBits: Double(cornerRadius).bitPattern,
                tailBits: Double(tailRadius).bitPattern
            )
            guard lastPathKey != key else { return }
            lastPathKey = key
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let insetRect = bounds.insetBy(dx: 0.25, dy: 0.25)
            shape.path = Self.asymmetricCGPath(
                in: insetRect.width > 1 && insetRect.height > 1 ? insetRect : bounds,
                radius: cornerRadius,
                bottomTrailing: tailRadius
            )
            effectiveAppearance.performAsCurrentDrawingAppearance {
                shape.fillColor = fillColor.cgColor
                shape.strokeColor = Self.userBorderColor.cgColor
            }
            CATransaction.commit()
        }

        private static func asymmetricCGPath(in rect: NSRect, radius: CGFloat, bottomTrailing: CGFloat) -> CGPath {
            let maxR = min(rect.width, rect.height) * 0.5
            let tl = min(radius, maxR)
            let tr = min(radius, maxR)
            let bl = min(radius, maxR)
            let br = min(bottomTrailing, maxR)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: rect.minX + tl, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
            path.addArc(center: CGPoint(x: rect.maxX - tr, y: rect.minY + tr),
                        radius: tr, startAngle: -.pi / 2, endAngle: 0, clockwise: false)
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
            path.addArc(center: CGPoint(x: rect.maxX - br, y: rect.maxY - br),
                        radius: br, startAngle: 0, endAngle: .pi / 2, clockwise: false)
            path.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
            path.addArc(center: CGPoint(x: rect.minX + bl, y: rect.maxY - bl),
                        radius: bl, startAngle: .pi / 2, endAngle: .pi, clockwise: false)
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tl))
            path.addArc(center: CGPoint(x: rect.minX + tl, y: rect.minY + tl),
                        radius: tl, startAngle: .pi, endAngle: .pi * 1.5, clockwise: false)
            path.closeSubpath()
            return path
        }
    }

    /// Pure-AppKit reusable message cell: eliminates per-row `NSHostingView` +
    /// `.id(id)` SwiftUI teardown/rebuild during scrolling while preserving
    /// native multi-block selection, hover copy, time separators and media prep.
}

#endif

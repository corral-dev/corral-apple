import Foundation
import ImageIO
import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Fast ImageIO inspection & frame timing helpers for animated images (GIF/APNG/WebP).
nonisolated enum AnimatedImageData {
    private static let minFrameDelay: TimeInterval = 0.02
    private static let defaultFrameDelay: TimeInterval = 0.1

    /// Returns true if the encoded image bytes contain more than one frame.
    /// Fast header pre-check avoids instantiating `CGImageSource` for JPEGs/BMPs.
    nonisolated static func isAnimated(_ data: Data) -> Bool {
        guard data.count >= 12, mayBeAnimatedContainer(data) else { return false }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetCount(source) > 1
    }

    nonisolated static func isAnimated(at url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(source) > 1
    }

    /// Reads the frame-0 pixel dimensions without decoding pixel buffers.
    nonisolated static func pixelSize(of data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = props[kCGImagePropertyPixelHeight] as? CGFloat,
              width > 0, height > 0 else {
            return nil
        }
        return CGSize(width: width, height: height)
    }

    /// Per-frame playback delay matching WebKit/Safari clamping for 0/sub-20ms GIF frames.
    nonisolated static func frameDelay(in source: CGImageSource, at index: Int) -> TimeInterval {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else {
            return defaultFrameDelay
        }
        if let gif = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
            if let unclamped = gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double, unclamped > 0 {
                return unclamped < minFrameDelay ? defaultFrameDelay : unclamped
            }
            if let clamped = gif[kCGImagePropertyGIFDelayTime] as? Double, clamped > 0 {
                return clamped < minFrameDelay ? defaultFrameDelay : clamped
            }
        }
        if let webp = properties[kCGImagePropertyWebPDictionary] as? [CFString: Any] {
            if let unclamped = webp[kCGImagePropertyWebPUnclampedDelayTime] as? Double, unclamped > 0 {
                return unclamped < minFrameDelay ? defaultFrameDelay : unclamped
            }
            if let clamped = webp[kCGImagePropertyWebPDelayTime] as? Double, clamped > 0 {
                return clamped < minFrameDelay ? defaultFrameDelay : clamped
            }
        }
        if let png = properties[kCGImagePropertyPNGDictionary] as? [CFString: Any] {
            if let unclamped = png[kCGImagePropertyAPNGUnclampedDelayTime] as? Double, unclamped > 0 {
                return unclamped < minFrameDelay ? defaultFrameDelay : unclamped
            }
            if let clamped = png[kCGImagePropertyAPNGDelayTime] as? Double, clamped > 0 {
                return clamped < minFrameDelay ? defaultFrameDelay : clamped
            }
        }
        return defaultFrameDelay
    }

    nonisolated private static func mayBeAnimatedContainer(_ data: Data) -> Bool {
        // GIF87a / GIF89a
        if data.starts(with: [0x47, 0x49, 0x46, 0x38]) { return true }
        // PNG (possible APNG)
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return true }
        // WebP (RIFF....WEBP)
        if data.starts(with: [0x52, 0x49, 0x46, 0x46]),
           data.count >= 12,
           data[8] == 0x57, data[9] == 0x45, data[10] == 0x42, data[11] == 0x50 {
            return true
        }
        return false
    }
}

// MARK: - macOS Native Animated Image View

#if os(macOS)
/// Layer-backed `NSImageView` that natively plays animated GIFs while passing
/// all mouse/hit-test events through to enclosing SwiftUI or AppKit handlers.
final class PassthroughAnimatedNSImageView: NSImageView {
    private var currentData: Data?
    private var hasAnimatedContent = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        wantsLayer = true
        layer?.masksToBounds = true
        imageScaling = .scaleProportionallyUpOrDown
        imageAlignment = .alignCenter
        imageFrameStyle = .none
        isEditable = false
        animates = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .vertical)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func setAnimatedData(_ data: Data?, fallback: NSImage? = nil) {
        if let data, data == currentData {
            syncAnimationState()
            return
        }
        currentData = data
        if let data, let animated = NSImage(data: data) {
            hasAnimatedContent = AnimatedImageData.isAnimated(data)
            self.image = animated
        } else {
            hasAnimatedContent = false
            self.image = fallback
        }
        syncAnimationState()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncAnimationState()
    }

    override func viewDidHide() {
        super.viewDidHide()
        syncAnimationState()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        syncAnimationState()
    }

    private func syncAnimationState() {
        let shouldAnimate = hasAnimatedContent && window != nil && !isHiddenOrHasHiddenAncestor
        if animates != shouldAnimate {
            animates = shouldAnimate
        }
    }
}

struct AnimatedPlatformImageView: NSViewRepresentable {
    let animatedData: Data
    var fallbackImage: PlatformImage? = nil
    var maxPixelSize: CGFloat = 1024

    func makeNSView(context: Context) -> PassthroughAnimatedNSImageView {
        let view = PassthroughAnimatedNSImageView(frame: .zero)
        view.setAnimatedData(animatedData, fallback: fallbackImage)
        return view
    }

    func updateNSView(_ nsView: PassthroughAnimatedNSImageView, context: Context) {
        nsView.setAnimatedData(animatedData, fallback: fallbackImage)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PassthroughAnimatedNSImageView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }
}
#endif

// MARK: - iOS / iPadOS Animated Image View

#if os(iOS)
/// `UIImageView` subclass that plays multi-frame GIF/APNG/WebP images via
/// `CGImageSource` + `CADisplayLink` with bounded per-frame downsampling,
/// exact per-frame durations, and automatic pause when off-window or hidden.
final class AnimatedGIFUIImageView: UIImageView {
    private static let fullCacheFrameLimit = 48

    private final class DisplayLinkProxy: NSObject {
        weak var owner: AnimatedGIFUIImageView?
        init(owner: AnimatedGIFUIImageView) { self.owner = owner }
        @objc func tick(_ link: CADisplayLink) {
            if let owner {
                owner.handleDisplayLink(link)
            } else {
                link.invalidate()
            }
        }
    }

    private var currentData: Data?
    private var imageSource: CGImageSource?
    private(set) var frameCount = 0
    private var frameDelays: [TimeInterval] = []
    private var frameCache: [Int: UIImage] = [:]
    private(set) var currentFrameIndex = 0
    private(set) var renderedFrameAdvanceCount = 0
    private var elapsedInFrame: TimeInterval = 0
    private var lastTimestamp: CFTimeInterval = 0
    private var maxPixelSize: CGFloat = 1024
    private var displayLink: CADisplayLink?

    override var isHidden: Bool {
        didSet { syncAnimationState() }
    }

    func setAnimatedData(_ data: Data?, fallback: UIImage? = nil, maxPixelSize: CGFloat = 1024) {
        if let data, data == currentData, abs(self.maxPixelSize - maxPixelSize) < 1 {
            syncAnimationState()
            return
        }
        stopAnimation()
        currentData = data
        self.maxPixelSize = maxPixelSize
        imageSource = nil
        frameCount = 0
        frameDelays = []
        frameCache.removeAll(keepingCapacity: false)
        currentFrameIndex = 0
        renderedFrameAdvanceCount = 0
        elapsedInFrame = 0
        lastTimestamp = 0

        guard let data,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            self.image = fallback
            return
        }
        let count = CGImageSourceGetCount(source)
        guard count > 1 else {
            self.image = fallback ?? decodeFrame(from: source, at: 0, maxPixelSize: maxPixelSize)
            return
        }

        imageSource = source
        frameCount = count
        frameDelays = (0..<count).map { AnimatedImageData.frameDelay(in: source, at: $0) }
        if let first = decodeFrame(from: source, at: 0, maxPixelSize: maxPixelSize) {
            frameCache[0] = first
            self.image = first
        } else {
            self.image = fallback
        }
        syncAnimationState()
    }

    func clearAnimatedData() {
        stopAnimation()
        currentData = nil
        imageSource = nil
        frameCount = 0
        frameDelays = []
        frameCache.removeAll(keepingCapacity: false)
        currentFrameIndex = 0
        renderedFrameAdvanceCount = 0
        elapsedInFrame = 0
        lastTimestamp = 0
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            stopAnimation()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        syncAnimationState()
    }

    private func syncAnimationState() {
        let shouldAnimate = frameCount > 1 && imageSource != nil && window != nil && !isHidden
        if shouldAnimate {
            startAnimationIfNeeded()
        } else {
            stopAnimation()
        }
    }

    private func startAnimationIfNeeded() {
        guard displayLink == nil else { return }
        lastTimestamp = 0
        let proxy = DisplayLinkProxy(owner: self)
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopAnimation() {
        displayLink?.invalidate()
        displayLink = nil
        lastTimestamp = 0
    }

    private func handleDisplayLink(_ link: CADisplayLink) {
        guard frameCount > 1, let source = imageSource else {
            stopAnimation()
            return
        }
        if lastTimestamp == 0 {
            lastTimestamp = link.timestamp
            return
        }
        let delta = min(max(0, link.timestamp - lastTimestamp), 0.25)
        lastTimestamp = link.timestamp
        elapsedInFrame += delta

        var delay = frameDelays[currentFrameIndex]
        var advanced = false
        var steps = 0
        while elapsedInFrame >= delay && steps < 4 {
            elapsedInFrame -= delay
            currentFrameIndex = (currentFrameIndex + 1) % frameCount
            delay = frameDelays[currentFrameIndex]
            advanced = true
            steps += 1
        }
        guard advanced else { return }

        let nextImage: UIImage?
        if let cached = frameCache[currentFrameIndex] {
            nextImage = cached
        } else if let decoded = decodeFrame(from: source, at: currentFrameIndex, maxPixelSize: maxPixelSize) {
            if frameCount <= Self.fullCacheFrameLimit {
                frameCache[currentFrameIndex] = decoded
            } else {
                if frameCache.count >= 6 {
                    frameCache.removeAll(keepingCapacity: true)
                }
                frameCache[currentFrameIndex] = decoded
            }
            nextImage = decoded
        } else {
            nextImage = nil
        }
        if let nextImage {
            self.image = nextImage
            renderedFrameAdvanceCount += 1
        }
    }

    private func decodeFrame(from source: CGImageSource, at index: Int, maxPixelSize: CGFloat) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

struct AnimatedPlatformImageView: UIViewRepresentable {
    let animatedData: Data
    var fallbackImage: PlatformImage? = nil
    var maxPixelSize: CGFloat = 640

    func makeUIView(context: Context) -> AnimatedGIFUIImageView {
        let view = AnimatedGIFUIImageView(frame: .zero)
        view.contentMode = .scaleAspectFit
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.setAnimatedData(animatedData, fallback: fallbackImage, maxPixelSize: maxPixelSize)
        return view
    }

    func updateUIView(_ uiView: AnimatedGIFUIImageView, context: Context) {
        uiView.setAnimatedData(animatedData, fallback: fallbackImage, maxPixelSize: maxPixelSize)
    }

    static func dismantleUIView(_ uiView: AnimatedGIFUIImageView, coordinator: ()) {
        uiView.clearAnimatedData()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: AnimatedGIFUIImageView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }
}
#endif

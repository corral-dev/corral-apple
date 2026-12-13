#if os(iOS)
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import Corral

@MainActor
final class FloatingImagePreviewTests: XCTestCase {
    func testDismissThresholdUsesDistanceAndVelocity() {
        XCTAssertFalse(FloatingImagePreviewLayout.shouldDismiss(translationY: 0, velocityY: 0))
        XCTAssertFalse(FloatingImagePreviewLayout.shouldDismiss(translationY: -120, velocityY: -400))
        XCTAssertFalse(FloatingImagePreviewLayout.shouldDismiss(translationY: 85, velocityY: 120))
        XCTAssertFalse(FloatingImagePreviewLayout.shouldDismiss(translationY: 12, velocityY: 700))

        XCTAssertTrue(FloatingImagePreviewLayout.shouldDismiss(translationY: 100, velocityY: 0))
        XCTAssertTrue(FloatingImagePreviewLayout.shouldDismiss(translationY: 25, velocityY: 500))
        XCTAssertTrue(FloatingImagePreviewLayout.shouldDismiss(translationY: 70, velocityY: 560))
    }

    func testDragProgressScaleBackdropAndAspectFitMath() {
        XCTAssertEqual(FloatingImagePreviewLayout.dragProgress(translationY: -40), 0)
        XCTAssertEqual(FloatingImagePreviewLayout.dragProgress(translationY: 120), 0.5, accuracy: 0.001)
        XCTAssertEqual(FloatingImagePreviewLayout.dragProgress(translationY: 400), 1.0, accuracy: 0.001)

        XCTAssertEqual(FloatingImagePreviewLayout.dragScale(progress: 0), 1.0, accuracy: 0.001)
        XCTAssertEqual(FloatingImagePreviewLayout.dragScale(progress: 1), 0.84, accuracy: 0.001)

        XCTAssertEqual(FloatingImagePreviewLayout.backdropAlpha(progress: 0), 1.0, accuracy: 0.001)
        XCTAssertEqual(FloatingImagePreviewLayout.backdropAlpha(progress: 1), 0.15, accuracy: 0.001)

        XCTAssertGreaterThan(FloatingImagePreviewLayout.rubberBand(50), 0)
        XCTAssertLessThan(FloatingImagePreviewLayout.rubberBand(50), 50)

        let landscapeFit = FloatingImagePreviewLayout.aspectFitSize(
            imageSize: CGSize(width: 1600, height: 800),
            containerSize: CGSize(width: 390, height: 844)
        )
        XCTAssertEqual(landscapeFit, CGSize(width: 390, height: 195))

        let portraitFit = FloatingImagePreviewLayout.aspectFitSize(
            imageSize: CGSize(width: 600, height: 1800),
            containerSize: CGSize(width: 390, height: 844)
        )
        XCTAssertEqual(portraitFit, CGSize(width: 281, height: 844))
    }

    func testPreviewableImageClassification() {
        XCTAssertTrue(FloatingImagePreviewItem.isPreviewableImage(filename: "shot.png"))
        XCTAssertTrue(FloatingImagePreviewItem.isPreviewableImage(filename: "photo.HEIC"))
        XCTAssertTrue(FloatingImagePreviewItem.isPreviewableImage(filename: "anim.webp"))
        XCTAssertTrue(FloatingImagePreviewItem.isPreviewableImage(filename: "blob", mime: "image/jpeg"))

        XCTAssertFalse(FloatingImagePreviewItem.isPreviewableImage(filename: "icon.svg", mime: "image/svg+xml"))
        XCTAssertFalse(FloatingImagePreviewItem.isPreviewableImage(filename: "spec.pdf", mime: "application/pdf"))
        XCTAssertFalse(FloatingImagePreviewItem.isPreviewableImage(filename: "README.md", mime: "text/markdown"))
    }

    func testControllerMountsImmediatelyWithInitialImageAndUpgradesAsync() async throws {
        let initial = makeSolidImage(size: CGSize(width: 320, height: 240), color: .systemGreen)
        let upgraded = makeSolidImage(size: CGSize(width: 1200, height: 900), color: .systemYellow)
        var dismissedID: UUID?

        let item = FloatingImagePreviewItem(
            title: "Sample Preview",
            initialImage: initial,
            loadFull: {
                try? await Task.sleep(for: .milliseconds(40))
                return FloatingImagePreviewItem.LoadedPayload(image: upgraded, fileURL: nil)
            }
        )

        let controller = FloatingImagePreviewController(item: item) { closedID in
            dismissedID = closedID
        }

        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousWindow?.makeKeyAndVisible()
        }

        controller.view.layoutIfNeeded()

        let imageView = try XCTUnwrap(findImageView(identifier: "image.preview.image", in: controller.view))
        XCTAssertTrue(imageView.image === initial)
        XCTAssertEqual(imageView.frame.size.width, 390, accuracy: 1)
        XCTAssertEqual(imageView.frame.size.height, 293, accuracy: 1)

        let closeButton = try XCTUnwrap(findButton(identifier: "image.preview.close", in: controller.view))
        let shareButton = try XCTUnwrap(findButton(identifier: "image.preview.share", in: controller.view))
        XCTAssertGreaterThanOrEqual(closeButton.frame.width, 44)
        XCTAssertGreaterThanOrEqual(closeButton.frame.height, 44)
        XCTAssertGreaterThanOrEqual(shareButton.frame.width, 44)
        XCTAssertGreaterThanOrEqual(shareButton.frame.height, 44)
        XCTAssertTrue(shareButton.isEnabled)

        try await Task.sleep(for: .milliseconds(150))
        controller.view.layoutIfNeeded()
        let currentImageView = try XCTUnwrap(findImageView(identifier: "image.preview.image", in: controller.view))
        XCTAssertTrue(currentImageView.image === upgraded)

        controller.dismissAnimated()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(dismissedID, item.id)
    }

    func testChatImageLoaderOpensFloatingPreviewImmediatelyOnIOS() {
        let loader = ChatImageLoader(client: nil, hostID: "h1", sessionKey: "s1")
        let cached = makeSolidImage(size: CGSize(width: 240, height: 180), color: .systemTeal)
        loader.seedDebugPreview(cached, seq: 1, ref: "assets/demo.png")

        loader.openFullImage(seq: 1, ref: "assets/demo.png", name: "demo.png")

        XCTAssertNotNil(loader.floatingPreview)
        XCTAssertEqual(loader.floatingPreview?.title, "demo.png")
        XCTAssertTrue(loader.floatingPreview?.initialImage === cached)
        XCTAssertNil(loader.previewURL)
    }

    func testChatFileLoaderRoutesCachedImagesToFloatingViewerAndPDFToQuickLook() throws {
        let loader = ChatFileLoader(client: nil, hostID: "h1", sessionKey: "s1")
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-file-preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let imageURL = tempDir.appendingPathComponent("shot.png")
        let pdfURL = tempDir.appendingPathComponent("spec.pdf")
        try XCTUnwrap(makeSolidImage(size: CGSize(width: 64, height: 64), color: .systemBlue).pngData()).write(to: imageURL)
        try Data("%PDF-1.4\n".utf8).write(to: pdfURL)

        let imageFile = LoadedChatFile(
            id: "img-1",
            localURL: imageURL,
            name: "shot.png",
            displayPath: "~/shot.png",
            mime: "image/png",
            size: 128,
            sha256: "img-sha",
            targetLine: nil
        )
        let pdfFile = LoadedChatFile(
            id: "pdf-1",
            localURL: pdfURL,
            name: "spec.pdf",
            displayPath: "~/spec.pdf",
            mime: "application/pdf",
            size: 16,
            sha256: "pdf-sha",
            targetLine: nil
        )

        loader.presentNonMarkdownForTesting(imageFile, inViewer: false)
        XCTAssertEqual(loader.floatingImagePreview?.title, "shot.png")
        XCTAssertEqual(loader.floatingImagePreview?.fileURL, imageURL)
        XCTAssertNil(loader.quickLookURL)

        loader.presentNonMarkdownForTesting(pdfFile, inViewer: true)
        XCTAssertEqual(loader.viewerQuickLookURL, pdfURL)
        XCTAssertNil(loader.viewerFloatingImagePreview)
    }

    func testChatImageLoaderBuildsMultiMessageConversationGalleryInOrder() {
        let loader = ChatImageLoader(client: nil, hostID: "h1", sessionKey: "s1")
        let img1 = makeSolidImage(size: CGSize(width: 200, height: 150), color: .systemRed)
        let img2 = makeSolidImage(size: CGSize(width: 200, height: 150), color: .systemBlue)
        let img3 = makeSolidImage(size: CGSize(width: 200, height: 150), color: .systemGreen)
        loader.seedDebugPreview(img1, seq: 1, ref: "a.png")
        loader.seedDebugPreview(img2, seq: 1, ref: "b.png")
        loader.seedDebugPreview(img3, seq: 3, ref: "c.png")

        let messages = [
            RichMessage(seq: 1, role: "user", text: "![First](a.png) and b.png"),
            RichMessage(seq: 2, role: "assistant", text: "Text only"),
            RichMessage(seq: 3, role: "assistant", text: "![Third](c.png) and missing.png"),
        ]
        loader.visibleMessagesProvider = { messages }

        loader.openFullImage(seq: 1, ref: "b.png", name: "b.png")

        let item = loader.floatingPreview
        XCTAssertEqual(item?.pages.count, 3)
        XCTAssertEqual(item?.initialIndex, 1)
        XCTAssertEqual(item?.pages.map(\.title), ["First", "b.png", "Third"])
        XCTAssertTrue(item?.pages[0].initialImage === img1)
        XCTAssertTrue(item?.pages[1].initialImage === img2)
        XCTAssertTrue(item?.pages[2].initialImage === img3)
    }

    func testControllerRendersMultiPageGalleryAndUpdatesPageIndicatorOnSwipe() async throws {
        let img1 = makeSolidImage(size: CGSize(width: 320, height: 240), color: .systemGreen)
        let img2 = makeSolidImage(size: CGSize(width: 320, height: 240), color: .systemBlue)
        let img3 = makeSolidImage(size: CGSize(width: 320, height: 240), color: .systemOrange)
        let item = FloatingImagePreviewItem(
            pages: [
                FloatingImagePage(key: "p1", title: "One", initialImage: img1),
                FloatingImagePage(key: "p2", title: "Two", initialImage: img2),
                FloatingImagePage(key: "p3", title: "Three", initialImage: img3),
            ],
            initialIndex: 1
        )
        let controller = FloatingImagePreviewController(item: item) { _ in }

        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousWindow?.makeKeyAndVisible()
        }

        controller.view.layoutIfNeeded()
        let collection = try XCTUnwrap(findView(ofType: UICollectionView.self, in: controller.view))
        let pageLabel = try XCTUnwrap(findLabel(identifier: "image.preview.page", in: controller.view))
        XCTAssertEqual(controller.currentIndex, 1)
        XCTAssertEqual(pageLabel.text, "2 / 3")

        let pageWidth = collection.bounds.width
        collection.setContentOffset(CGPoint(x: pageWidth * 2, y: 0), animated: false)
        controller.scrollViewDidScroll(collection)
        XCTAssertEqual(controller.currentIndex, 2)
        XCTAssertEqual(pageLabel.text, "3 / 3")
    }

    func testAnimatedGIFDetectionEncoderAndLoaderCache() throws {
        let gifData = try XCTUnwrap(makeAnimatedGIF(frameCount: 2, delay: 0.12))
        XCTAssertTrue(AnimatedImageData.isAnimated(gifData))

        let staticGIF = try XCTUnwrap(makeAnimatedGIF(frameCount: 1, delay: 0.12))
        XCTAssertFalse(AnimatedImageData.isAnimated(staticGIF))

        let pngData = try XCTUnwrap(makeSolidImage(size: CGSize(width: 40, height: 30), color: .systemBlue).pngData())
        XCTAssertFalse(AnimatedImageData.isAnimated(pngData))

        let encodedGIF = try XCTUnwrap(ImageAttachmentEncoder.encode(gifData))
        let roundTripped = try XCTUnwrap(Data(base64Encoded: encodedGIF.base64))
        XCTAssertEqual(roundTripped, gifData)

        let loader = ChatImageLoader(client: nil, hostID: "gif-host", sessionKey: "gif-session")
        loader.seedDebugAnimatedPreview(gifData, seq: 7, ref: "assets/demo.gif")
        XCTAssertEqual(loader.cachedAnimatedData(seq: 7, ref: "assets/demo.gif", tier: .low), gifData)

        let rendered = loader.rendered(text: "Check ![demo](assets/demo.gif)", dark: false, seq: 7)
        let ns = NSAttributedString(rendered)
        var foundAnimated = false
        ns.enumerateAttribute(.attachment, in: NSRange(location: 0, length: ns.length)) { value, _, _ in
            if let attachment = value as? ChatImageAttachment, attachment.animatedData == gifData {
                foundAnimated = true
            }
        }
        XCTAssertTrue(foundAnimated)
    }

    func testFloatingPreviewPlaysAnimatedGIFInZoomableCell() async throws {
        let gifData = try XCTUnwrap(makeAnimatedGIF(frameCount: 3, delay: 0.06))
        let firstFrame = try XCTUnwrap(UIImage(data: gifData))

        let item = FloatingImagePreviewItem(
            pages: [
                FloatingImagePage(
                    key: "gif-1",
                    title: "anim.gif",
                    initialImage: firstFrame,
                    animatedData: gifData
                )
            ],
            initialIndex: 0
        )
        let controller = FloatingImagePreviewController(item: item) { _ in }
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousWindow?.makeKeyAndVisible()
        }

        controller.view.layoutIfNeeded()
        let animatedView = try XCTUnwrap(findView(ofType: AnimatedGIFUIImageView.self, in: controller.view))
        XCTAssertEqual(animatedView.frameCount, 3)
        let frame0 = try XCTUnwrap(animatedView.image)
        var sawDifferentFrame = false
        for _ in 0..<25 {
            try await Task.sleep(for: .milliseconds(30))
            if animatedView.renderedFrameAdvanceCount > 0, animatedView.image !== frame0 {
                sawDifferentFrame = true
                break
            }
        }
        XCTAssertGreaterThan(animatedView.renderedFrameAdvanceCount, 0)
        XCTAssertTrue(sawDifferentFrame)
    }

    private func makeAnimatedGIF(frameCount: Int, delay: TimeInterval) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            out, UTType.gif.identifier as CFString, frameCount, nil
        ) else { return nil }
        let gifProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ]
        CGImageDestinationSetProperties(dest, gifProps as CFDictionary)
        let frameProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: delay,
                kCGImagePropertyGIFUnclampedDelayTime: delay,
            ]
        ]
        let colors: [UIColor] = [.systemRed, .systemBlue, .systemGreen]
        for idx in 0..<frameCount {
            let img = makeSolidImage(size: CGSize(width: 64, height: 48), color: colors[idx % colors.count])
            guard let cg = img.cgImage else { return nil }
            CGImageDestinationAddImage(dest, cg, frameProps as CFDictionary)
        }
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    private func makeSolidImage(size: CGSize, color: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }

    private func findView<T: UIView>(ofType type: T.Type, in root: UIView) -> T? {
        if let hit = root as? T { return hit }
        for subview in root.subviews {
            if let hit = findView(ofType: type, in: subview) { return hit }
        }
        return nil
    }

    private func findButton(identifier: String, in root: UIView) -> UIButton? {
        if let button = root as? UIButton, button.accessibilityIdentifier == identifier {
            return button
        }
        for subview in root.subviews {
            if let hit = findButton(identifier: identifier, in: subview) { return hit }
        }
        return nil
    }

    private func findLabel(identifier: String, in root: UIView) -> UILabel? {
        if let label = root as? UILabel, label.accessibilityIdentifier == identifier {
            return label
        }
        for subview in root.subviews {
            if let hit = findLabel(identifier: identifier, in: subview) { return hit }
        }
        return nil
    }

    private func findImageView(identifier: String, in root: UIView) -> UIImageView? {
        if let imageView = root as? UIImageView, imageView.accessibilityIdentifier == identifier {
            return imageView
        }
        for subview in root.subviews {
            if let hit = findImageView(identifier: identifier, in: subview) { return hit }
        }
        return nil
    }
}
#endif

#if os(iOS)
import ImageIO
import SwiftUI
import UIKit

/// Pure gesture & layout math for `FloatingImagePreviewController`, exposed for unit tests.
nonisolated enum FloatingImagePreviewLayout {
    static let dismissDistanceThreshold: CGFloat = 100
    static let dismissVelocityThreshold: CGFloat = 500
    static let dismissMinDistanceForVelocity: CGFloat = 20
    static let dismissProjectedThreshold: CGFloat = 150
    static let maxDecodePixelSize: CGFloat = 3200
    static let doubleTapZoomScale: CGFloat = 2.5
    static let maximumZoomScale: CGFloat = 5.0
    static let pageGap: CGFloat = 16

    static func shouldDismiss(translationY: CGFloat, velocityY: CGFloat) -> Bool {
        if translationY >= dismissDistanceThreshold { return true }
        if velocityY >= dismissVelocityThreshold, translationY >= dismissMinDistanceForVelocity {
            return true
        }
        let projectedY = translationY + velocityY * 0.15
        return translationY > 0 && projectedY >= dismissProjectedThreshold
    }

    static func dragProgress(translationY: CGFloat) -> CGFloat {
        min(1, max(0, translationY / 240))
    }

    static func dragScale(progress: CGFloat) -> CGFloat {
        1.0 - progress * 0.16
    }

    static func backdropAlpha(progress: CGFloat) -> CGFloat {
        max(0, 1.0 - progress * 0.85)
    }

    static func rubberBand(_ distance: CGFloat, limit: CGFloat = 80) -> CGFloat {
        guard distance > 0, limit > 0 else { return 0 }
        return (distance * limit) / (distance + limit)
    }

    static func aspectFitSize(imageSize: CGSize, containerSize: CGSize) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return containerSize
        }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        return CGSize(
            width: max(1, (imageSize.width * scale).rounded()),
            height: max(1, (imageSize.height * scale).rounded())
        )
    }

    static func clampedPageIndex(_ index: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(0, index), count - 1)
    }

    static func pageIndex(offsetX: CGFloat, pageWidth: CGFloat, count: Int) -> Int {
        guard count > 0, pageWidth > 0 else { return 0 }
        return clampedPageIndex(Int((offsetX / pageWidth).rounded()), count: count)
    }
}

/// One swipeable image page inside `FloatingImagePreviewItem`.
struct FloatingImagePage {
    let key: String
    let title: String
    let initialImage: UIImage?
    let fileURL: URL?
    let animatedData: Data?
    let loadFull: (@MainActor () async -> FloatingImagePreviewItem.LoadedPayload?)?

    init(
        key: String = UUID().uuidString,
        title: String,
        initialImage: UIImage? = nil,
        fileURL: URL? = nil,
        animatedData: Data? = nil,
        loadFull: (@MainActor () async -> FloatingImagePreviewItem.LoadedPayload?)? = nil
    ) {
        self.key = key
        self.title = title
        self.initialImage = initialImage
        self.fileURL = fileURL
        self.animatedData = animatedData
        self.loadFull = loadFull
    }
}

/// Payload for presenting a floating gesture-driven image gallery on iOS/iPadOS.
struct FloatingImagePreviewItem: Identifiable {
    struct LoadedPayload: Sendable {
        let image: UIImage?
        let fileURL: URL?
        let animatedData: Data?

        init(image: UIImage?, fileURL: URL?, animatedData: Data? = nil) {
            self.image = image
            self.fileURL = fileURL
            self.animatedData = animatedData
        }
    }

    let id: UUID
    let pages: [FloatingImagePage]
    let initialIndex: Int
    let onDismiss: (() -> Void)?

    var title: String {
        pages.indices.contains(initialIndex) ? pages[initialIndex].title : ""
    }

    var initialImage: UIImage? {
        pages.indices.contains(initialIndex) ? pages[initialIndex].initialImage : nil
    }

    var fileURL: URL? {
        pages.indices.contains(initialIndex) ? pages[initialIndex].fileURL : nil
    }

    init(
        id: UUID = UUID(),
        title: String,
        initialImage: UIImage? = nil,
        fileURL: URL? = nil,
        loadFull: (@MainActor () async -> LoadedPayload?)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.id = id
        self.pages = [
            FloatingImagePage(
                title: title,
                initialImage: initialImage,
                fileURL: fileURL,
                loadFull: loadFull
            )
        ]
        self.initialIndex = 0
        self.onDismiss = onDismiss
    }

    init(
        id: UUID = UUID(),
        pages: [FloatingImagePage],
        initialIndex: Int = 0,
        onDismiss: (() -> Void)? = nil
    ) {
        self.id = id
        self.pages = pages
        self.initialIndex = FloatingImagePreviewLayout.clampedPageIndex(initialIndex, count: pages.count)
        self.onDismiss = onDismiss
    }

    static func isPreviewableImage(filename: String, mime: String? = nil) -> Bool {
        let ext = (filename as NSString).pathExtension.lowercased()
        if ChatImageReference.imageExtensions.contains(ext) { return true }
        if let mime = mime?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           mime.hasPrefix("image/"), !mime.contains("svg") {
            return true
        }
        return false
    }

    nonisolated static func decodeImage(from url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return decodeImage(from: source)
    }

    nonisolated static func decodeImage(data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return decodeImage(from: source)
    }

    nonisolated private static func decodeImage(from source: CGImageSource) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: FloatingImagePreviewLayout.maxDecodePixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

extension View {
    /// Presents a floating full-screen gesture-driven image viewer on iOS/iPadOS.
    func floatingImagePreview(_ item: Binding<FloatingImagePreviewItem?>) -> some View {
        background {
            FloatingImagePreviewAnchor(item: item)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - SwiftUI Presenter Anchor

private struct FloatingImagePreviewAnchor: UIViewControllerRepresentable {
    @Binding var item: FloatingImagePreviewItem?

    func makeCoordinator() -> Coordinator {
        Coordinator(itemBinding: $item)
    }

    func makeUIViewController(context: Context) -> AnchorViewController {
        let vc = AnchorViewController()
        vc.onWindowAvailable = { [weak coordinator = context.coordinator] in
            coordinator?.syncPresentationIfNeeded()
        }
        context.coordinator.anchorViewController = vc
        return vc
    }

    func updateUIViewController(_ uiViewController: AnchorViewController, context: Context) {
        context.coordinator.itemBinding = $item
        context.coordinator.anchorViewController = uiViewController
        context.coordinator.syncPresentationIfNeeded()
    }

    static func dismantleUIViewController(_ uiViewController: AnchorViewController, coordinator: Coordinator) {
        coordinator.teardown()
    }

    final class AnchorViewController: UIViewController {
        var onWindowAvailable: (() -> Void)?

        override func loadView() {
            let empty = UIView(frame: .zero)
            empty.isHidden = true
            empty.isUserInteractionEnabled = false
            view = empty
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            if parent != nil {
                onWindowAvailable?()
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            onWindowAvailable?()
        }
    }

    @MainActor
    final class Coordinator {
        var itemBinding: Binding<FloatingImagePreviewItem?>
        weak var anchorViewController: AnchorViewController?

        private var presentedID: UUID?
        private weak var presentedController: FloatingImagePreviewController?
        private var pendingCleanup: (() -> Void)?
        private var retryScheduled = false

        init(itemBinding: Binding<FloatingImagePreviewItem?>) {
            self.itemBinding = itemBinding
        }

        func syncPresentationIfNeeded() {
            let currentItem = itemBinding.wrappedValue
            if let currentItem {
                guard presentedID != currentItem.id else { return }
                if let existing = presentedController {
                    existing.dismissImmediately { [weak self] in
                        self?.finishDismissCleanup(for: nil)
                        self?.syncPresentationIfNeeded()
                    }
                    return
                }
                guard let presenter = resolvedPresenter() else {
                    scheduleRetry()
                    return
                }
                present(currentItem, from: presenter)
            } else if let existing = presentedController {
                existing.dismissAnimated()
            } else if let cleanup = pendingCleanup {
                pendingCleanup = nil
                presentedID = nil
                cleanup()
            }
        }

        func teardown() {
            if let existing = presentedController {
                existing.dismissImmediately(completion: nil)
                presentedController = nil
            }
            presentedID = nil
            let cleanup = pendingCleanup
            pendingCleanup = nil
            cleanup?()
        }

        private func resolvedPresenter() -> UIViewController? {
            guard let anchor = anchorViewController, anchor.view.window != nil else { return nil }
            var presenter: UIViewController = anchor.parent ?? anchor
            while let parent = presenter.parent, !(parent is UINavigationController) {
                presenter = parent
            }
            while let next = presenter.presentedViewController, !next.isBeingDismissed {
                presenter = next
            }
            return presenter
        }

        private func scheduleRetry() {
            guard !retryScheduled else { return }
            retryScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                retryScheduled = false
                syncPresentationIfNeeded()
            }
        }

        private func present(_ item: FloatingImagePreviewItem, from presenter: UIViewController) {
            presentedID = item.id
            pendingCleanup = item.onDismiss
            let controller = FloatingImagePreviewController(item: item) { [weak self] closedID in
                self?.finishDismissCleanup(for: closedID)
            }
            presentedController = controller
            presenter.present(controller, animated: false)
        }

        private func finishDismissCleanup(for closedID: UUID?) {
            if let closedID, presentedID != closedID {
                return
            }
            let cleanup = pendingCleanup
            pendingCleanup = nil
            presentedID = nil
            presentedController = nil
            if itemBinding.wrappedValue?.id == closedID || closedID == nil {
                itemBinding.wrappedValue = nil
            }
            cleanup?()
        }
    }
}

// MARK: - Zoomable Gallery Page Cell

@MainActor
private final class FloatingImagePageCell: UICollectionViewCell, UIScrollViewDelegate {
    static let reuseIdentifier = "FloatingImagePageCell"

    let scrollView = UIScrollView()
    let imageView = AnimatedGIFUIImageView()
    private let loadingIndicator = UIActivityIndicatorView(style: .medium)
    private lazy var unavailableStack = makeUnavailableStack()
    private let unavailableLabel = UILabel()

    private var currentImage: UIImage?
    private var lastScrollBoundsSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        let halfGap = FloatingImagePreviewLayout.pageGap * 0.5
        scrollView.delegate = self
        scrollView.backgroundColor = .clear
        scrollView.clipsToBounds = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = FloatingImagePreviewLayout.maximumZoomScale
        scrollView.bouncesZoom = true
        scrollView.alwaysBounceVertical = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.accessibilityIdentifier = "image.preview.pageScroll"
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(scrollView)

        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.isUserInteractionEnabled = true
        imageView.accessibilityIgnoresInvertColors = true
        imageView.isAccessibilityElement = true
        imageView.accessibilityTraits = .image
        imageView.accessibilityIdentifier = "image.preview.image"
        scrollView.addSubview(imageView)

        loadingIndicator.color = .white
        loadingIndicator.hidesWhenStopped = true
        loadingIndicator.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(loadingIndicator)

        unavailableStack.isHidden = true
        unavailableStack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(unavailableStack)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: halfGap),
            scrollView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -halfGap),
            scrollView.topAnchor.constraint(equalTo: contentView.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            loadingIndicator.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            loadingIndicator.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            unavailableStack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            unavailableStack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            unavailableStack.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: Space.xl),
            unavailableStack.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -Space.xl),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        currentImage = nil
        imageView.clearAnimatedData()
        imageView.image = nil
        imageView.layer.cornerRadius = 0
        scrollView.zoomScale = 1.0
        loadingIndicator.stopAnimating()
        unavailableStack.isHidden = true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let boundsSize = scrollView.bounds.size
        guard boundsSize.width > 0, boundsSize.height > 0 else { return }
        if lastScrollBoundsSize != boundsSize {
            lastScrollBoundsSize = boundsSize
            layoutImageForCurrentBounds(resetZoom: true)
        }
    }

    var isAtMinimumZoom: Bool {
        scrollView.zoomScale <= scrollView.minimumZoomScale + 0.01
    }

    func configure(title: String, image: UIImage?, animatedData: Data? = nil, isLoading: Bool, isFailed: Bool) {
        imageView.accessibilityLabel = title
        unavailableLabel.text = String(format: String(localized: "chat.image.unavailable %@"), title)
        applyImage(image, animatedData: animatedData, resetZoom: true)
        if image == nil && isLoading {
            loadingIndicator.startAnimating()
        } else {
            loadingIndicator.stopAnimating()
        }
        unavailableStack.isHidden = !(image == nil && isFailed)
    }

    func updateImage(_ image: UIImage?, animatedData: Data? = nil, isLoading: Bool, isFailed: Bool) {
        if let image {
            let keepZoom = currentImage != nil && !isAtMinimumZoom
            applyImage(image, animatedData: animatedData, resetZoom: !keepZoom)
        } else if !isLoading {
            loadingIndicator.stopAnimating()
            if currentImage == nil && isFailed {
                unavailableStack.isHidden = false
            }
        }
    }

    func resetZoomIfNeeded() {
        guard !isAtMinimumZoom else { return }
        scrollView.setZoomScale(scrollView.minimumZoomScale, animated: false)
        layoutImageForCurrentBounds(resetZoom: true)
    }

    func setDragCornerRadius(_ radius: CGFloat) {
        imageView.layer.cornerCurve = .continuous
        imageView.layer.cornerRadius = radius
    }

    func containsImagePoint(from gesture: UIGestureRecognizer) -> Bool {
        guard currentImage != nil else { return false }
        let point = gesture.location(in: imageView)
        return imageView.bounds.contains(point)
    }

    func handleDoubleTap(from gesture: UIGestureRecognizer, animated: Bool) {
        guard currentImage != nil else { return }
        if scrollView.zoomScale > scrollView.minimumZoomScale + 0.05 {
            scrollView.setZoomScale(scrollView.minimumZoomScale, animated: animated)
            return
        }
        let point = gesture.location(in: imageView)
        guard imageView.bounds.contains(point) else { return }
        let targetScale = min(FloatingImagePreviewLayout.doubleTapZoomScale, scrollView.maximumZoomScale)
        let width = scrollView.bounds.width / targetScale
        let height = scrollView.bounds.height / targetScale
        let rect = CGRect(
            x: point.x - width * 0.5,
            y: point.y - height * 0.5,
            width: width,
            height: height
        )
        scrollView.zoom(to: rect, animated: animated)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        currentImage == nil ? nil : imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        updateScrollViewContentInset()
    }

    private func applyImage(_ image: UIImage?, animatedData: Data? = nil, resetZoom: Bool) {
        currentImage = image
        if let animatedData {
            imageView.setAnimatedData(animatedData, fallback: image, maxPixelSize: 1600)
        } else {
            imageView.clearAnimatedData()
            imageView.image = image
        }
        if image != nil {
            loadingIndicator.stopAnimating()
            unavailableStack.isHidden = true
        }
        layoutImageForCurrentBounds(resetZoom: resetZoom)
    }

    private func layoutImageForCurrentBounds(resetZoom: Bool) {
        let containerSize = scrollView.bounds.size
        guard containerSize.width > 0, containerSize.height > 0 else { return }
        guard let image = currentImage else {
            imageView.frame = .zero
            scrollView.contentSize = .zero
            scrollView.contentInset = .zero
            return
        }
        if resetZoom {
            scrollView.zoomScale = 1.0
        }
        let fitSize = FloatingImagePreviewLayout.aspectFitSize(imageSize: image.size, containerSize: containerSize)
        if resetZoom || isAtMinimumZoom {
            imageView.transform = .identity
            imageView.frame = CGRect(origin: .zero, size: fitSize)
            scrollView.contentSize = fitSize
        }
        updateScrollViewContentInset()
    }

    private func updateScrollViewContentInset() {
        let boundsSize = scrollView.bounds.size
        let contentSize = scrollView.contentSize
        let horizontal = max(0, (boundsSize.width - contentSize.width) * 0.5)
        let vertical = max(0, (boundsSize.height - contentSize.height) * 0.5)
        scrollView.contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }

    private func makeUnavailableStack() -> UIStackView {
        let icon = UIImageView(
            image: UIImage(
                systemName: "photo",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 36, weight: .regular)
            )
        )
        icon.tintColor = UIColor.white.withAlphaComponent(0.75)
        icon.contentMode = .scaleAspectFit

        unavailableLabel.font = .preferredFont(forTextStyle: .subheadline)
        unavailableLabel.adjustsFontForContentSizeCategory = true
        unavailableLabel.textColor = UIColor.white.withAlphaComponent(0.85)
        unavailableLabel.textAlignment = .center
        unavailableLabel.numberOfLines = 3

        let stack = UIStackView(arrangedSubviews: [icon, unavailableLabel])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = Space.sm
        return stack
    }
}

// MARK: - Floating Gesture Gallery Controller

@MainActor
final class FloatingImagePreviewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UIGestureRecognizerDelegate {
    private struct PageState {
        var image: UIImage?
        var fileURL: URL?
        var animatedData: Data?
        var isLoading = false
        var isFailed = false
        var didFinishLoad = false
    }

    private let item: FloatingImagePreviewItem
    private let onDidDismiss: (UUID) -> Void

    private let backdropView = UIView()
    private let flowLayout = UICollectionViewFlowLayout()
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: flowLayout)
    private let controlsContainer = UIView()
    private let pageLabel = UILabel()
    private var pageBadgeView: UIView?

    private var shareButton: UIButton?
    private var closeButton: UIButton?

    private var pageStates: [Int: PageState] = [:]
    private var loadTasks: [Int: Task<Void, Never>] = [:]
    private(set) var currentIndex: Int

    private var lastBoundsSize: CGSize = .zero
    private var hasAppliedInitialPageOffset = false
    private var controlsVisible = true
    private var didRunAppearAnimation = false
    private var isDraggingToDismiss = false
    private var isDismissing = false
    private var didNotifyDismiss = false

    private lazy var dismissPanGesture = UIPanGestureRecognizer(target: self, action: #selector(handleDismissPan(_:)))
    private lazy var doubleTapGesture = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
    private lazy var singleTapGesture = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))

    init(item: FloatingImagePreviewItem, onDidDismiss: @escaping (UUID) -> Void) {
        self.item = item
        self.currentIndex = item.initialIndex
        self.onDidDismiss = onDidDismiss
        super.init(nibName: nil, bundle: nil)
        for (index, page) in item.pages.enumerated() {
            pageStates[index] = PageState(image: page.initialImage, fileURL: page.fileURL, animatedData: page.animatedData)
        }
        modalPresentationStyle = .overFullScreen
        modalPresentationCapturesStatusBarAppearance = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var preferredStatusBarStyle: UIStatusBarStyle {
        .lightContent
    }

    override var prefersStatusBarHidden: Bool {
        !controlsVisible
    }

    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation {
        .fade
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        backdropView.backgroundColor = .black
        backdropView.alpha = 0
        backdropView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(backdropView)

        flowLayout.scrollDirection = .horizontal
        flowLayout.minimumLineSpacing = 0
        flowLayout.minimumInteritemSpacing = 0

        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(FloatingImagePageCell.self, forCellWithReuseIdentifier: FloatingImagePageCell.reuseIdentifier)
        collectionView.backgroundColor = .clear
        collectionView.clipsToBounds = false
        collectionView.isPagingEnabled = true
        collectionView.isScrollEnabled = item.pages.count > 1
        collectionView.alwaysBounceHorizontal = item.pages.count > 1
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.showsVerticalScrollIndicator = false
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.accessibilityIdentifier = "image.preview.gallery"
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)

        setupControls()

        let halfGap = FloatingImagePreviewLayout.pageGap * 0.5
        NSLayoutConstraint.activate([
            backdropView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdropView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backdropView.topAnchor.constraint(equalTo: view.topAnchor),
            backdropView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: -halfGap),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: halfGap),
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        setupGestures()
        updatePageIndicatorAndShare()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didRunAppearAnimation else { return }
        didRunAppearAnimation = true
        runAppearAnimation()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let boundsSize = view.bounds.size
        guard boundsSize.width > 0, boundsSize.height > 0 else { return }
        let pageWidth = boundsSize.width + FloatingImagePreviewLayout.pageGap
        let targetItemSize = CGSize(width: pageWidth, height: boundsSize.height)
        if lastBoundsSize != boundsSize || flowLayout.itemSize != targetItemSize {
            lastBoundsSize = boundsSize
            flowLayout.itemSize = targetItemSize
            flowLayout.invalidateLayout()
            collectionView.layoutIfNeeded()
            if !isDraggingToDismiss && !collectionView.isDragging && !collectionView.isDecelerating {
                let targetOffset = CGPoint(x: CGFloat(currentIndex) * pageWidth, y: 0)
                collectionView.setContentOffset(targetOffset, animated: false)
                collectionView.layoutIfNeeded()
            }
            hasAppliedInitialPageOffset = true
        }
        for cell in collectionView.visibleCells {
            cell.setNeedsLayout()
            cell.layoutIfNeeded()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        cancelAllLoads()
        if isBeingDismissed || presentingViewController == nil {
            notifyDismissIfNeeded()
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        dismissAnimated()
        return true
    }

    // MARK: - UICollectionViewDataSource & Delegate

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        item.pages.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: FloatingImagePageCell.reuseIdentifier,
            for: indexPath
        ) as? FloatingImagePageCell else {
            return UICollectionViewCell()
        }
        let index = indexPath.item
        let page = item.pages[index]
        let state = pageStates[index] ?? PageState(image: page.initialImage, fileURL: page.fileURL)
        cell.configure(
            title: page.title,
            image: state.image,
            animatedData: state.animatedData,
            isLoading: state.isLoading,
            isFailed: state.isFailed
        )
        startLoadingPageIfNeeded(at: index)
        return cell
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        if flowLayout.itemSize.width > FloatingImagePreviewLayout.pageGap, flowLayout.itemSize.height > 0 {
            return flowLayout.itemSize
        }
        let boundsSize = view.bounds.size
        if boundsSize.width > 0, boundsSize.height > 0 {
            return CGSize(width: boundsSize.width + FloatingImagePreviewLayout.pageGap, height: boundsSize.height)
        }
        return collectionView.bounds.size
    }

    func collectionView(
        _ collectionView: UICollectionView,
        didEndDisplaying cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        (cell as? FloatingImagePageCell)?.resetZoomIfNeeded()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === collectionView, hasAppliedInitialPageOffset else { return }
        let nextIndex = FloatingImagePreviewLayout.pageIndex(
            offsetX: collectionView.contentOffset.x,
            pageWidth: collectionView.bounds.width,
            count: item.pages.count
        )
        if nextIndex != currentIndex {
            currentIndex = nextIndex
            updatePageIndicatorAndShare()
        }
    }

    // MARK: - Controls & Chrome

    private func setupControls() {
        controlsContainer.overrideUserInterfaceStyle = .dark
        controlsContainer.alpha = 0
        controlsContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controlsContainer)

        let share = makeFloatingButton(
            systemImage: "square.and.arrow.up",
            label: String(localized: "action.share"),
            identifier: "image.preview.share"
        ) { [weak self] in
            self?.presentShareSheet()
        }
        shareButton = share

        let close = makeFloatingButton(
            systemImage: "xmark",
            label: String(localized: "action.dismiss"),
            identifier: "image.preview.close"
        ) { [weak self] in
            self?.dismissAnimated()
        }
        closeButton = close

        controlsContainer.addSubview(share)
        controlsContainer.addSubview(close)

        let badge = makePageBadge()
        badge.isHidden = item.pages.count <= 1
        pageBadgeView = badge
        controlsContainer.addSubview(badge)

        NSLayoutConstraint.activate([
            controlsContainer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: Space.base),
            controlsContainer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -Space.base),
            controlsContainer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Space.sm),
            controlsContainer.heightAnchor.constraint(equalToConstant: TouchTarget.minimum),

            share.leadingAnchor.constraint(equalTo: controlsContainer.leadingAnchor),
            share.centerYAnchor.constraint(equalTo: controlsContainer.centerYAnchor),
            share.widthAnchor.constraint(equalToConstant: TouchTarget.minimum),
            share.heightAnchor.constraint(equalToConstant: TouchTarget.minimum),

            badge.centerXAnchor.constraint(equalTo: controlsContainer.centerXAnchor),
            badge.centerYAnchor.constraint(equalTo: controlsContainer.centerYAnchor),
            badge.heightAnchor.constraint(equalToConstant: 32),
            badge.leadingAnchor.constraint(greaterThanOrEqualTo: share.trailingAnchor, constant: Space.sm),
            badge.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -Space.sm),

            close.trailingAnchor.constraint(equalTo: controlsContainer.trailingAnchor),
            close.centerYAnchor.constraint(equalTo: controlsContainer.centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: TouchTarget.minimum),
            close.heightAnchor.constraint(equalToConstant: TouchTarget.minimum),
        ])
    }

    private func makePageBadge() -> UIView {
        let effect: UIVisualEffect
        if #available(iOS 26.0, *) {
            effect = UIGlassEffect(style: .regular)
        } else {
            effect = UIBlurEffect(style: .systemChromeMaterialDark)
        }
        let container = UIVisualEffectView(effect: effect)
        container.layer.cornerRadius = 16
        container.layer.cornerCurve = .continuous
        container.clipsToBounds = true
        container.translatesAutoresizingMaskIntoConstraints = false

        pageLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        pageLabel.textColor = .white
        pageLabel.textAlignment = .center
        pageLabel.accessibilityIdentifier = "image.preview.page"
        pageLabel.translatesAutoresizingMaskIntoConstraints = false
        container.contentView.addSubview(pageLabel)

        NSLayoutConstraint.activate([
            pageLabel.leadingAnchor.constraint(equalTo: container.contentView.leadingAnchor, constant: Space.md),
            pageLabel.trailingAnchor.constraint(equalTo: container.contentView.trailingAnchor, constant: -Space.md),
            pageLabel.centerYAnchor.constraint(equalTo: container.contentView.centerYAnchor),
        ])
        return container
    }

    private func makeFloatingButton(
        systemImage: String,
        label: String,
        identifier: String,
        action: @escaping @MainActor () -> Void
    ) -> UIButton {
        var config: UIButton.Configuration
        if #available(iOS 26.0, *) {
            config = .glass()
        } else {
            config = .filled()
            config.baseBackgroundColor = UIColor.black.withAlphaComponent(0.48)
            config.baseForegroundColor = .white
        }
        config.cornerStyle = .capsule
        config.image = UIImage(
            systemName: systemImage,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        )
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
        button.accessibilityLabel = label
        button.accessibilityIdentifier = identifier
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    private var activeCell: FloatingImagePageCell? {
        collectionView.cellForItem(at: IndexPath(item: currentIndex, section: 0)) as? FloatingImagePageCell
    }

    private var canShareCurrentPage: Bool {
        guard let state = pageStates[currentIndex] else { return false }
        return state.fileURL != nil || state.image != nil
    }

    private func updatePageIndicatorAndShare() {
        if item.pages.count > 1 {
            pageLabel.text = "\(currentIndex + 1) / \(item.pages.count)"
            pageBadgeView?.isHidden = false
        } else {
            pageLabel.text = nil
            pageBadgeView?.isHidden = true
        }
        shareButton?.isEnabled = canShareCurrentPage
    }

    // MARK: - Gestures

    private func setupGestures() {
        dismissPanGesture.maximumNumberOfTouches = 1
        dismissPanGesture.delegate = self
        view.addGestureRecognizer(dismissPanGesture)

        doubleTapGesture.numberOfTapsRequired = 2
        doubleTapGesture.delegate = self
        collectionView.addGestureRecognizer(doubleTapGesture)

        singleTapGesture.numberOfTapsRequired = 1
        singleTapGesture.require(toFail: doubleTapGesture)
        singleTapGesture.delegate = self
        view.addGestureRecognizer(singleTapGesture)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard !isDismissing else { return false }
        if gestureRecognizer === dismissPanGesture {
            guard !collectionView.isDragging && !collectionView.isDecelerating else {
                return false
            }
            guard activeCell?.isAtMinimumZoom ?? true else {
                return false
            }
            let velocity = dismissPanGesture.velocity(in: view)
            return abs(velocity.y) > abs(velocity.x) * 1.1
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let touchedView = touch.view, touchedView.isDescendant(of: controlsContainer) {
            return false
        }
        return true
    }

    @objc private func handleDismissPan(_ gesture: UIPanGestureRecognizer) {
        guard !isDismissing else { return }
        let translation = gesture.translation(in: view)
        let velocity = gesture.velocity(in: view)

        switch gesture.state {
        case .began:
            isDraggingToDismiss = true
            collectionView.isScrollEnabled = false
            fallthrough

        case .changed:
            let progress = FloatingImagePreviewLayout.dragProgress(translationY: translation.y)
            let scale = FloatingImagePreviewLayout.dragScale(progress: progress)
            let dx = translation.x * 0.75
            let dy: CGFloat = if translation.y >= 0 {
                translation.y
            } else {
                -FloatingImagePreviewLayout.rubberBand(-translation.y)
            }

            collectionView.transform = CGAffineTransform(translationX: dx, y: dy)
                .scaledBy(x: scale, y: scale)
            activeCell?.setDragCornerRadius(progress * 18)
            backdropView.alpha = FloatingImagePreviewLayout.backdropAlpha(progress: progress)
            controlsContainer.alpha = controlsVisible ? max(0, 1.0 - progress * 3.0) : 0

        case .ended:
            if FloatingImagePreviewLayout.shouldDismiss(translationY: translation.y, velocityY: velocity.y) {
                dismissAfterDrag(translation: translation, velocity: velocity)
            } else {
                snapBackAfterDrag()
            }

        case .cancelled, .failed:
            snapBackAfterDrag()

        default:
            break
        }
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        guard !isDismissing, !isDraggingToDismiss else { return }
        let animated = !UIAccessibility.isReduceMotionEnabled
        activeCell?.handleDoubleTap(from: gesture, animated: animated)
    }

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        guard !isDismissing, !isDraggingToDismiss else { return }
        let tappedOnImage = activeCell?.containsImagePoint(from: gesture) ?? false
        if !tappedOnImage, activeCell?.isAtMinimumZoom ?? true {
            dismissAnimated()
            return
        }
        controlsVisible.toggle()
        let targetAlpha: CGFloat = controlsVisible ? 1 : 0
        let duration: TimeInterval = UIAccessibility.isReduceMotionEnabled ? 0.12 : 0.18
        UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.controlsContainer.alpha = targetAlpha
            self.setNeedsStatusBarAppearanceUpdate()
        }
    }

    // MARK: - Per-Page Async Loading

    private func startLoadingPageIfNeeded(at index: Int) {
        guard item.pages.indices.contains(index), loadTasks[index] == nil else { return }
        var state = pageStates[index] ?? PageState()
        guard !state.didFinishLoad else { return }
        let page = item.pages[index]

        if (state.image == nil || state.animatedData == nil), let fileURL = state.fileURL, page.loadFull == nil {
            guard !state.isFailed else { return }
            state.isLoading = true
            pageStates[index] = state
            loadTasks[index] = Task { [weak self] in
                let (decoded, animatedData) = await Task.detached(priority: .userInitiated) { () -> (UIImage?, Data?) in
                    let anim: Data? = if AnimatedImageData.isAnimated(at: fileURL), let raw = try? Data(contentsOf: fileURL) {
                        raw
                    } else {
                        nil
                    }
                    return (FloatingImagePreviewItem.decodeImage(from: fileURL), anim)
                }.value
                guard let self, !Task.isCancelled else { return }
                self.loadTasks[index] = nil
                var updated = self.pageStates[index] ?? PageState()
                updated.isLoading = false
                updated.didFinishLoad = true
                if let animatedData {
                    updated.animatedData = animatedData
                }
                if let decoded {
                    updated.image = decoded
                    updated.isFailed = false
                } else if updated.image == nil {
                    updated.isFailed = true
                }
                self.pageStates[index] = updated
                self.visibleCell(at: index)?.updateImage(
                    updated.image,
                    animatedData: updated.animatedData,
                    isLoading: false,
                    isFailed: updated.isFailed
                )
                if index == self.currentIndex {
                    self.shareButton?.isEnabled = self.canShareCurrentPage
                }
            }
            return
        }

        guard let loadFull = page.loadFull else { return }
        state.isLoading = true
        pageStates[index] = state
        loadTasks[index] = Task { [weak self] in
            let payload = await loadFull()
            guard let self, !Task.isCancelled else { return }
            self.loadTasks[index] = nil
            var updated = self.pageStates[index] ?? PageState()
            updated.isLoading = false
            updated.didFinishLoad = true
            if let fileURL = payload?.fileURL {
                updated.fileURL = fileURL
            }
            if let animatedData = payload?.animatedData {
                updated.animatedData = animatedData
            }
            if let fullImage = payload?.image {
                updated.image = fullImage
                updated.isFailed = false
            } else if updated.image == nil {
                updated.isFailed = true
            }
            self.pageStates[index] = updated
            self.visibleCell(at: index)?.updateImage(
                updated.image,
                animatedData: updated.animatedData,
                isLoading: false,
                isFailed: updated.isFailed
            )
            if index == self.currentIndex {
                self.shareButton?.isEnabled = self.canShareCurrentPage
            }
        }
    }

    private func visibleCell(at index: Int) -> FloatingImagePageCell? {
        let indexPath = IndexPath(item: index, section: 0)
        if let cell = collectionView.cellForItem(at: indexPath) as? FloatingImagePageCell {
            return cell
        }
        return collectionView.visibleCells
            .compactMap { $0 as? FloatingImagePageCell }
            .first { collectionView.indexPath(for: $0) == indexPath }
    }

    private func cancelAllLoads() {
        for task in loadTasks.values {
            task.cancel()
        }
        loadTasks.removeAll()
    }

    // MARK: - Transitions & Actions

    private func runAppearAnimation() {
        if UIAccessibility.isReduceMotionEnabled {
            collectionView.alpha = 0
            UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut]) {
                self.backdropView.alpha = 1
                self.collectionView.alpha = 1
                self.controlsContainer.alpha = self.controlsVisible ? 1 : 0
            }
            return
        }

        collectionView.alpha = 0
        collectionView.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
        UIView.animate(
            withDuration: 0.24,
            delay: 0,
            usingSpringWithDamping: 0.9,
            initialSpringVelocity: 0.4,
            options: [.allowUserInteraction]
        ) {
            self.backdropView.alpha = 1
            self.collectionView.alpha = 1
            self.collectionView.transform = .identity
            self.controlsContainer.alpha = self.controlsVisible ? 1 : 0
        }
    }

    private func snapBackAfterDrag() {
        isDraggingToDismiss = false
        collectionView.isScrollEnabled = item.pages.count > 1

        if UIAccessibility.isReduceMotionEnabled {
            collectionView.transform = .identity
            activeCell?.setDragCornerRadius(0)
            backdropView.alpha = 1
            controlsContainer.alpha = controlsVisible ? 1 : 0
            return
        }
        UIView.animate(
            withDuration: 0.28,
            delay: 0,
            usingSpringWithDamping: 0.86,
            initialSpringVelocity: 0,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            self.collectionView.transform = .identity
            self.activeCell?.setDragCornerRadius(0)
            self.backdropView.alpha = 1
            self.controlsContainer.alpha = self.controlsVisible ? 1 : 0
        }
    }

    private func dismissAfterDrag(translation: CGPoint, velocity: CGPoint) {
        guard !isDismissing else { return }
        isDismissing = true
        isDraggingToDismiss = false
        cancelAllLoads()

        if UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.14, delay: 0, options: [.curveEaseOut]) {
                self.backdropView.alpha = 0
                self.collectionView.alpha = 0
                self.controlsContainer.alpha = 0
            } completion: { _ in
                self.finishModalDismiss()
            }
            return
        }

        let targetY = max(view.bounds.height * 0.72, translation.y + max(velocity.y * 0.18, 220))
        let targetX = translation.x * 0.75 + velocity.x * 0.12
        UIView.animate(
            withDuration: 0.20,
            delay: 0,
            options: [.beginFromCurrentState, .curveEaseOut]
        ) {
            self.collectionView.transform = CGAffineTransform(translationX: targetX, y: targetY)
                .scaledBy(x: 0.76, y: 0.76)
            self.collectionView.alpha = 0
            self.backdropView.alpha = 0
            self.controlsContainer.alpha = 0
        } completion: { _ in
            self.finishModalDismiss()
        }
    }

    func dismissAnimated() {
        guard !isDismissing else { return }
        isDismissing = true
        cancelAllLoads()

        let duration: TimeInterval = UIAccessibility.isReduceMotionEnabled ? 0.14 : 0.20
        UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
            self.backdropView.alpha = 0
            self.collectionView.alpha = 0
            self.controlsContainer.alpha = 0
            if !UIAccessibility.isReduceMotionEnabled {
                self.collectionView.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
            }
        } completion: { _ in
            self.finishModalDismiss()
        }
    }

    func dismissImmediately(completion: (() -> Void)?) {
        guard !isDismissing else {
            completion?()
            return
        }
        isDismissing = true
        cancelAllLoads()
        if presentingViewController != nil {
            dismiss(animated: false) { [weak self] in
                self?.notifyDismissIfNeeded()
                completion?()
            }
        } else {
            notifyDismissIfNeeded()
            completion?()
        }
    }

    private func finishModalDismiss() {
        if presentingViewController != nil {
            dismiss(animated: false) { [weak self] in
                self?.notifyDismissIfNeeded()
            }
        } else {
            notifyDismissIfNeeded()
        }
    }

    private func notifyDismissIfNeeded() {
        guard !didNotifyDismiss else { return }
        didNotifyDismiss = true
        onDidDismiss(item.id)
    }

    private func presentShareSheet() {
        guard let state = pageStates[currentIndex] else { return }
        var activityItems: [Any] = []
        if let fileURL = state.fileURL {
            activityItems.append(fileURL)
        } else if let image = state.image {
            activityItems.append(image)
        }
        guard !activityItems.isEmpty else { return }
        let activity = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
        if let popover = activity.popoverPresentationController, let shareButton {
            popover.sourceView = shareButton
            popover.sourceRect = shareButton.bounds
        }
        present(activity, animated: true)
    }
}
#endif

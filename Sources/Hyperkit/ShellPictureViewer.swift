#if os(iOS)
import UIKit

/// Pictures full screen, the way Photos shows them: swipe sideways between
/// them, pinch or double-tap to zoom, tap for the buttons, and drag one down
/// to put it back where it came from on the page.
///
/// Quick Look shows everything else. On a phone its sideways paging and its
/// swipe to close fought over the same drag, so pictures come here instead.
/// It is all UIKit; nothing of it is drawn by the page.
@MainActor
final class ShellPictureViewer: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let pictures: [URL]
    private var index: Int
    /// Where picture `i` stands on the page, in window coordinates, while it
    /// is on screen there: it grows out of that place and goes back into it.
    private let origin: (Int) -> CGRect?
    /// Called once, after the viewer is gone.
    var onClose: (() -> Void)?

    private let backdrop = UIView()
    private let pager = UIScrollView()
    private var pages: [Page] = []
    private let close = UIButton()
    private let share = UIButton()
    private let drag = UIPanGestureRecognizer()
    private var chrome = true
    private var shown = false
    private var closing = false

    init(pictures: [URL], at index: Int, origin: @escaping (Int) -> CGRect?) {
        self.pictures = pictures
        self.index = min(max(index, 0), max(pictures.count - 1, 0))
        self.origin = origin
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalPresentationCapturesStatusBarAppearance = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var prefersStatusBarHidden: Bool { !chrome }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    override var prefersHomeIndicatorAutoHidden: Bool { !chrome }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        backdrop.backgroundColor = .black
        backdrop.frame = view.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(backdrop)

        pager.isPagingEnabled = true
        pager.showsHorizontalScrollIndicator = false
        pager.showsVerticalScrollIndicator = false
        pager.contentInsetAdjustmentBehavior = .never
        pager.delegate = self
        view.addSubview(pager)
        pages = pictures.map { _ in Page() }
        pages.forEach { pager.addSubview($0) }

        button(close, symbol: "xmark", label: "Close") { [weak self] in self?.dismissing(velocity: 0) }
        button(share, symbol: "square.and.arrow.up", label: "Share") { [weak self] in self?.sharing() }

        let twice = UITapGestureRecognizer(target: self, action: #selector(zoom(_:)))
        twice.numberOfTapsRequired = 2
        view.addGestureRecognizer(twice)
        let once = UITapGestureRecognizer(target: self, action: #selector(toggle))
        once.require(toFail: twice)
        view.addGestureRecognizer(once)

        drag.addTarget(self, action: #selector(dragged(_:)))
        drag.delegate = self
        view.addGestureRecognizer(drag)
        // A sideways drag pages; a downward one is ours. Paging waits the
        // moment it takes the drag to say which.
        pager.panGestureRecognizer.require(toFail: drag)
    }

    private func button(_ button: UIButton, symbol: String, label: String, action: @escaping () -> Void) {
        var look = UIButton.Configuration.glass()
        look.image = UIImage(systemName: symbol)
        look.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        look.cornerStyle = .capsule
        button.configuration = look
        button.accessibilityLabel = label
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        button.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(button)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44),
            button.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            button === close
                ? button.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16)
                : button.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        guard pager.frame.size != size else { return }
        pager.frame = view.bounds
        pager.contentSize = CGSize(width: size.width * CGFloat(pages.count), height: size.height)
        for (i, page) in pages.enumerated() {
            page.frame = CGRect(x: size.width * CGFloat(i), y: 0, width: size.width, height: size.height)
        }
        pager.contentOffset.x = size.width * CGFloat(index)
        load()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard !shown else { return }
        view.layoutIfNeeded()
        let page = pages[index]
        guard let picture = page.picture.image, let from = origin(index) else {
            backdrop.alpha = 0
            pager.alpha = 0
            setChrome(alpha: 0)
            return
        }
        // Grow out of the picture on the page.
        let flier = Self.flier(picture, frame: from)
        view.addSubview(flier)
        pager.isHidden = true
        backdrop.alpha = 0
        setChrome(alpha: 0)
        let to = page.picture.convert(page.picture.bounds, to: view)
        UIView.animate(springDuration: 0.4, bounce: 0.12) {
            flier.frame = to
            flier.layer.cornerRadius = 0
            self.backdrop.alpha = 1
            self.setChrome(alpha: 1)
        } completion: { _ in
            self.pager.isHidden = false
            flier.removeFromSuperview()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !shown else { return }
        shown = true
        if pager.alpha == 0 {
            UIView.animate(withDuration: 0.25) {
                self.backdrop.alpha = 1
                self.pager.alpha = 1
                self.setChrome(alpha: 1)
            }
        }
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        let keep = index
        coordinator.animate(alongsideTransition: { _ in
            self.index = keep
            self.view.setNeedsLayout()
            self.view.layoutIfNeeded()
        })
    }

    // MARK: Paging

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === pager, pager.bounds.width > 0 else { return }
        let now = Int((pager.contentOffset.x / pager.bounds.width).rounded())
        guard now != index, pages.indices.contains(now) else { return }
        pages[index].setZoomScale(pages[index].minimumZoomScale, animated: false)
        index = now
        load()
    }

    /// The picture on screen and its neighbours are read in; the rest let go.
    private func load() {
        for (i, page) in pages.enumerated() {
            if abs(i - index) <= 1 {
                if page.picture.image == nil { page.show(UIImage(contentsOfFile: pictures[i].path)) }
            } else if page.picture.image != nil {
                page.show(nil)
            }
        }
    }

    // MARK: Taps

    @objc private func toggle() {
        chrome.toggle()
        UIView.animate(withDuration: 0.2) {
            self.setChrome(alpha: self.chrome ? 1 : 0)
            self.setNeedsStatusBarAppearanceUpdate()
        }
        setNeedsUpdateOfHomeIndicatorAutoHidden()
    }

    private func setChrome(alpha: CGFloat) {
        let alpha = chrome ? alpha : 0
        close.alpha = alpha
        share.alpha = pictures.isEmpty ? 0 : alpha
    }

    @objc private func zoom(_ tap: UITapGestureRecognizer) {
        let page = pages[index]
        if page.zoomScale > page.minimumZoomScale {
            page.setZoomScale(page.minimumZoomScale, animated: true)
        } else {
            let point = tap.location(in: page.picture)
            let scale = min(page.maximumZoomScale, 2.5)
            let size = CGSize(width: page.bounds.width / scale, height: page.bounds.height / scale)
            page.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                 width: size.width, height: size.height), animated: true)
        }
    }

    private func sharing() {
        guard pictures.indices.contains(index) else { return }
        let sheet = UIActivityViewController(activityItems: [pictures[index]], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = share
        present(sheet, animated: true)
    }

    override func accessibilityPerformEscape() -> Bool {
        dismissing(velocity: 0)
        return true
    }

    // MARK: Drag down to put it back

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard gesture === drag else { return true }
        let page = pages[index]
        guard page.zoomScale <= page.minimumZoomScale + 0.01 else { return false }
        let velocity = drag.velocity(in: view)
        return velocity.y > 0 && velocity.y > abs(velocity.x)
    }

    @objc private func dragged(_ pan: UIPanGestureRecognizer) {
        let picture = pages[index].picture
        let moved = pan.translation(in: view)
        let away = max(0, moved.y) / max(view.bounds.height, 1)
        switch pan.state {
        case .began:
            setChrome(alpha: 0)
        case .changed:
            let scale = 1 - min(away, 0.5) * 0.5
            picture.transform = CGAffineTransform(translationX: moved.x, y: moved.y).scaledBy(x: scale, y: scale)
            backdrop.alpha = 1 - min(away * 2.5, 1)
        case .ended, .cancelled, .failed:
            let speed = pan.velocity(in: view).y
            if pan.state == .ended, moved.y > 100 || speed > 700 {
                dismissing(velocity: speed)
            } else {
                UIView.animate(springDuration: 0.35, bounce: 0.2) {
                    picture.transform = .identity
                    self.backdrop.alpha = 1
                    self.setChrome(alpha: 1)
                }
            }
        default:
            break
        }
    }

    /// Back into the picture on the page if it is on screen there, else
    /// down and away.
    private func dismissing(velocity: CGFloat) {
        guard !closing else { return }
        closing = true
        let page = pages[index]
        let from = page.picture.convert(page.picture.bounds, to: view)
        guard let picture = page.picture.image else { return finish(animated: true) }
        let flier = Self.flier(picture, frame: from)
        flier.layer.cornerRadius = 0
        view.addSubview(flier)
        pager.isHidden = true
        setChrome(alpha: 0)
        let to = origin(index)
        UIView.animate(springDuration: 0.38, bounce: to == nil ? 0 : 0.1,
                       initialSpringVelocity: to == nil ? max(velocity, 0) / max(view.bounds.height, 1) : 0) {
            if let to {
                flier.frame = to
                flier.layer.cornerRadius = 8
            } else {
                flier.center.y += self.view.bounds.height
                flier.alpha = 0
            }
            self.backdrop.alpha = 0
        } completion: { _ in
            self.finish(animated: false)
        }
    }

    private func finish(animated: Bool) {
        let done = onClose
        onClose = nil
        presentingViewController?.dismiss(animated: animated) { done?() }
    }

    private static func flier(_ picture: UIImage, frame: CGRect) -> UIImageView {
        let flier = UIImageView(image: picture)
        flier.contentMode = .scaleAspectFill
        flier.clipsToBounds = true
        flier.layer.cornerRadius = 8
        flier.frame = frame
        return flier
    }

    // MARK: One picture

    /// One picture that pinches and double-taps to zoom, centred while it is
    /// smaller than the screen.
    private final class Page: UIScrollView, UIScrollViewDelegate {
        let picture = UIImageView()

        override init(frame: CGRect) {
            super.init(frame: frame)
            delegate = self
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            decelerationRate = .fast
            minimumZoomScale = 1
            maximumZoomScale = 4
            picture.contentMode = .scaleAspectFit
            addSubview(picture)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        private var fitted = CGSize.zero

        func show(_ image: UIImage?) {
            zoomScale = 1
            picture.image = image
            fitted = .zero
            setNeedsLayout()
            layoutIfNeeded()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != fitted, zoomScale == minimumZoomScale else { return centre() }
            fitted = bounds.size
            let size = picture.image?.size ?? bounds.size
            let scale = min(bounds.width / max(size.width, 1), bounds.height / max(size.height, 1))
            picture.frame = CGRect(origin: .zero, size: CGSize(width: size.width * scale, height: size.height * scale))
            contentSize = picture.frame.size
            centre()
            contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
        }

        private func centre() {
            let x = max(0, (bounds.width - contentSize.width) / 2)
            let y = max(0, (bounds.height - contentSize.height) / 2)
            contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { centre() }
    }
}
#endif

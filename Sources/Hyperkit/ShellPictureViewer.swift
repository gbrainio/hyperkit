#if os(iOS)
import UIKit

/// Pictures full screen, the way Photos shows them: swipe sideways between
/// them, pinch or double-tap to zoom, tap for the buttons, and drag one down
/// to put it back where it came from on the page.
///
/// Quick Look shows everything else. On a phone its sideways paging and its
/// swipe to close fought over the same drag, so pictures come here instead.
/// It is all UIKit; nothing of it is drawn by the page.
///
/// A picture can open before its file is in, as the page drew it: the file
/// takes its place when it comes (`arrived`), at the same place and zoom,
/// and until then a small ring in the corner fills as it comes in.
@MainActor
final class ShellPictureViewer: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    /// One picture of the row: what the page drew of it, its file once that
    /// is in, and how much of it is in meanwhile.
    @MainActor
    final class Picture {
        fileprivate(set) var file: URL?
        let drawn: UIImage?
        /// Where it stands in the page.
        let frame: CGRect?
        /// How much of the file is in, 0 to 1, or nil while its size is not
        /// known.
        fileprivate(set) var fraction: Double?
        fileprivate(set) var failed = false

        init(file: URL? = nil, drawn: UIImage? = nil, frame: CGRect? = nil) {
            self.file = file
            self.drawn = drawn
            self.frame = frame
        }

        var coming: Bool { file == nil && !failed }
    }

    private(set) var pictures: [Picture]
    private(set) var index: Int
    /// Where a picture stands on the page, in window coordinates, while it
    /// is on screen there: it grows out of that place and goes back into it.
    private let origin: (Picture) -> CGRect?
    /// Called once, as the viewer starts to go.
    var onClose: (() -> Void)?

    private let backdrop = UIView()
    private let pager = UIScrollView()
    private var pages: [Page] = []
    private let close = UIButton()
    private let share = UIButton()
    private let status = Status()
    private let drag = UIPanGestureRecognizer()
    private var chrome = true
    private var shown = false
    private var closing = false
    /// The picture growing out of the page as the viewer opens.
    private var growing: UIImageView?

    init(pictures: [Picture], at index: Int, origin: @escaping (Picture) -> CGRect?) {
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

        status.translatesAutoresizingMaskIntoConstraints = false
        status.alpha = 0
        view.addSubview(status)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            status.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            status.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -12),
        ])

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
        guard pager.frame.size != view.bounds.size else { return }
        layoutPages()
    }

    private func layoutPages() {
        let size = view.bounds.size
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
        guard let picture = page.picture.image, let from = origin(pictures[index]) else {
            backdrop.alpha = 0
            pager.alpha = 0
            setChrome(alpha: 0)
            return
        }
        // Grow out of the picture on the page.
        let flier = Self.flier(picture, frame: from)
        view.addSubview(flier)
        growing = flier
        pager.isHidden = true
        backdrop.alpha = 0
        setChrome(alpha: 0)
        let to = page.picture.convert(page.picture.bounds, to: view)
        // Close and a drag down work from the first frame: a picture opened
        // by mistake goes straight back.
        UIView.animate(springDuration: 0.4, bounce: 0.12, initialSpringVelocity: 0, delay: 0,
                       options: [.allowUserInteraction]) {
            flier.frame = to
            flier.layer.cornerRadius = 0
            self.backdrop.alpha = 1
            self.setChrome(alpha: 1)
        } completion: { _ in
            flier.removeFromSuperview()
            if self.growing === flier { self.growing = nil }
            if !self.closing { self.pager.isHidden = false }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !shown else { return }
        shown = true
        if pager.alpha == 0 {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.allowUserInteraction]) {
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
        refreshChrome()
    }

    /// The picture on screen and its neighbours are read in; the rest let go.
    private func load() {
        for (i, page) in pages.enumerated() {
            if abs(i - index) <= 1 {
                let picture = pictures[i]
                guard page.picture.image == nil || page.file != picture.file else { continue }
                // The one in view keeps its place and zoom as its file
                // takes over from what the page drew, unless it is being
                // dragged away; the drag's end comes back here.
                if page.picture.image != nil, i == index, drag.state == .began || drag.state == .changed || closing {
                    continue
                }
                page.show(picture.file.flatMap { UIImage(contentsOfFile: $0.path) } ?? picture.drawn,
                          file: picture.file, keeping: i == index)
            } else if page.picture.image != nil {
                page.show(nil, file: nil, keeping: false)
            }
        }
    }

    // MARK: The file on its way

    /// How much of `picture`'s file is in.
    func progress(_ fraction: Double?, of picture: Picture) {
        guard picture.coming else { return }
        picture.fraction = fraction
        if pictures.indices.contains(index), pictures[index] === picture { status.show(picture) }
    }

    /// `picture`'s file is in: it takes the place of what the page drew.
    func arrived(_ file: URL, for picture: Picture) {
        picture.file = file
        picture.fraction = 1
        picture.failed = false
        guard isViewLoaded else { return }
        load()
        refreshChrome()
    }

    /// `picture`'s file did not come: what the page drew stays, and says so.
    func failed(_ picture: Picture) {
        guard picture.coming else { return }
        picture.failed = true
        guard isViewLoaded else { return }
        refreshChrome()
    }

    /// Pictures that join the row, before and after those already in it.
    /// The one in view stays in view.
    func add(before: [Picture], after: [Picture]) {
        guard !closing, !before.isEmpty || !after.isEmpty else { return }
        pictures = before + pictures + after
        index += before.count
        let added = (before + after).map { _ in Page() }
        pages = Array(added.prefix(before.count)) + pages + Array(added.dropFirst(before.count))
        added.forEach { pager.addSubview($0) }
        guard isViewLoaded, view.bounds.width > 0 else { return }
        layoutPages()
        refreshChrome()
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

    /// The buttons and the ring as they should be for the picture in view,
    /// shown or hidden as the buttons are now.
    private func refreshChrome() {
        setChrome(alpha: close.alpha > 0 ? 1 : 0)
    }

    private func setChrome(alpha: CGFloat) {
        let alpha = chrome ? alpha : 0
        close.alpha = alpha
        let picture = pictures.indices.contains(index) ? pictures[index] : nil
        // Share once there is a file to share.
        share.alpha = picture?.file == nil ? 0 : alpha
        share.isEnabled = picture?.file != nil
        // The ring is there while the file is on its way, or to say it did
        // not come; once it is in, it goes.
        guard let picture, picture.file == nil else {
            if status.alpha > 0 { UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState]) { self.status.alpha = 0 } }
            return
        }
        status.show(picture)
        let wanted: CGFloat = alpha > 0 ? 1 : 0
        guard status.alpha != wanted else { return }
        // A file in within a moment never shows it.
        UIView.animate(withDuration: 0.25, delay: wanted > 0 && picture.coming ? 0.3 : 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) { self.status.alpha = wanted }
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
        guard pictures.indices.contains(index), let file = pictures[index].file else { return }
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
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
                } completion: { _ in
                    // A file that came in during the drag takes its place.
                    self.load()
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
        // The look ends as the viewer starts to go: a file that comes in
        // while it goes opens nothing.
        ended()
        growing?.layer.removeAllAnimations()
        growing?.removeFromSuperview()
        growing = nil
        let page = pages[index]
        let from = page.picture.convert(page.picture.bounds, to: view)
        guard let picture = page.picture.image else { return finish(animated: true) }
        let flier = Self.flier(picture, frame: from)
        flier.layer.cornerRadius = 0
        view.addSubview(flier)
        pager.isHidden = true
        setChrome(alpha: 0)
        let to = origin(pictures[index])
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
        closing = true
        ended()
        presentingViewController?.dismiss(animated: animated)
    }

    private func ended() {
        let done = onClose
        onClose = nil
        done?()
    }

    // Taken away some other way (whatever presented it went): the look
    // ends all the same.
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { ended() }
    }

    private static func flier(_ picture: UIImage, frame: CGRect) -> UIImageView {
        let flier = UIImageView(image: picture)
        flier.contentMode = .scaleAspectFill
        flier.clipsToBounds = true
        flier.layer.cornerRadius = 8
        flier.frame = frame
        return flier
    }

    // MARK: The ring in the corner

    /// Small and still unless the file moves it: a ring that fills as the
    /// file comes in (an empty one while its size is not known), and a few
    /// words. Once the file is in it goes; if it does not come, it says so.
    private final class Status: UIView {
        private let ring = CAShapeLayer()
        private let track = CAShapeLayer()
        private let mark = UIImageView()
        private let words = UILabel()
        private let side: CGFloat = 14

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = UIColor.black.withAlphaComponent(0.45)
            layer.cornerCurve = .continuous
            let circle = UIView()
            circle.translatesAutoresizingMaskIntoConstraints = false
            let path = UIBezierPath(arcCenter: CGPoint(x: side / 2, y: side / 2), radius: side / 2 - 1,
                                    startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: true).cgPath
            for (shape, alpha) in [(track, 0.3), (ring, 0.9)] {
                shape.path = path
                shape.fillColor = nil
                shape.strokeColor = UIColor.white.withAlphaComponent(alpha).cgColor
                shape.lineWidth = 2
                shape.lineCap = .round
                circle.layer.addSublayer(shape)
            }
            ring.strokeEnd = 0
            mark.image = UIImage(systemName: "exclamationmark.circle",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .regular))
            mark.tintColor = UIColor.white.withAlphaComponent(0.85)
            mark.translatesAutoresizingMaskIntoConstraints = false
            mark.isHidden = true
            words.font = .preferredFont(forTextStyle: .caption1)
            words.adjustsFontForContentSizeCategory = true
            words.textColor = UIColor.white.withAlphaComponent(0.85)
            words.translatesAutoresizingMaskIntoConstraints = false
            [circle, mark, words].forEach(addSubview)
            NSLayoutConstraint.activate([
                circle.widthAnchor.constraint(equalToConstant: side),
                circle.heightAnchor.constraint(equalToConstant: side),
                circle.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                circle.centerYAnchor.constraint(equalTo: centerYAnchor),
                mark.centerXAnchor.constraint(equalTo: circle.centerXAnchor),
                mark.centerYAnchor.constraint(equalTo: circle.centerYAnchor),
                words.leadingAnchor.constraint(equalTo: circle.trailingAnchor, constant: 7),
                words.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
                words.topAnchor.constraint(equalTo: topAnchor, constant: 6),
                words.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            ])
            isAccessibilityElement = true
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            layer.cornerRadius = bounds.height / 2
        }

        func show(_ picture: Picture) {
            let failed = picture.failed
            track.isHidden = failed
            ring.isHidden = failed
            mark.isHidden = !failed
            // A picture the page drew is there already: what comes is its
            // full resolution. Without one, the file itself.
            let drawn = picture.drawn != nil
            words.text = failed
                ? (drawn ? "Full resolution didn\u{2019}t load" : "Didn\u{2019}t load")
                : (drawn ? "Loading full resolution" : "Loading")
            ring.strokeEnd = CGFloat(min(max(picture.fraction ?? 0, 0), 1))
            accessibilityLabel = words.text
            accessibilityValue = failed ? nil : picture.fraction.map { "\(Int($0 * 100)) percent" }
        }
    }

    // MARK: One picture

    /// One picture that pinches and double-taps to zoom, centred while it is
    /// smaller than the screen.
    private final class Page: UIScrollView, UIScrollViewDelegate {
        let picture = UIImageView()
        /// The file shown, or nil while it is what the page drew.
        private(set) var file: URL?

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

        /// Show `image`. `keeping`: one already shown gives way to it at the
        /// same part of the picture, zoomed as it was.
        func show(_ image: UIImage?, file: URL?, keeping: Bool) {
            let had = picture.image != nil
            self.file = file
            guard keeping, had, let image, picture.bounds.width > 0, picture.bounds.height > 0 else {
                zoomScale = 1
                picture.image = image
                fitted = .zero
                setNeedsLayout()
                layoutIfNeeded()
                return
            }
            let zoomed = zoomScale > minimumZoomScale + 0.01
            // The part in sight, as a share of the picture.
            let seen = convert(bounds, to: picture)
            let unit = CGRect(x: seen.minX / picture.bounds.width, y: seen.minY / picture.bounds.height,
                              width: seen.width / picture.bounds.width, height: seen.height / picture.bounds.height)
            UIView.transition(with: picture, duration: 0.25, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                self.zoomScale = 1
                self.picture.image = image
                self.fitted = .zero
                self.setNeedsLayout()
                self.layoutIfNeeded()
            }
            guard zoomed else { return }
            let size = picture.bounds.size
            zoom(to: CGRect(x: unit.minX * size.width, y: unit.minY * size.height,
                            width: unit.width * size.width, height: unit.height * size.height), animated: false)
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

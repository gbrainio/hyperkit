import SwiftUI
import WebKit
import UniformTypeIdentifiers
#if os(iOS)
import QuickLook
#else
import Quartz
#endif

/// Files the page offered to look at (`data-shell="preview"`): pictures, a
/// PDF, anything the system can show. They are fetched with the page's own
/// session into a folder of their own and shown by the system's own viewers:
/// on an iPhone or iPad pictures in `ShellPictureViewer`, anything else in
/// Quick Look, which moves between them, makes one larger, shares one and
/// (on a Mac) opens one in the app that owns it. Nothing of that is drawn or
/// imitated by the page.
///
/// One look at a time: from the tap until its viewer is closed, it is
/// `current`, and a tap meanwhile opens nothing more. The folder goes when
/// it is closed.
@MainActor
final class ShellPreview: NSObject {
    /// Where a look is. `opening`: tapped, its viewer not up yet (a file
    /// that is not a picture is on its way, or the picture's place in the
    /// page is being read). `open`: its viewer is up. `closed`: done, by
    /// whichever way it ended.
    enum Phase { case opening, open, closed }

    /// The one look under way, opening or open. Every way a look ends goes
    /// through `close()`, which clears it: the viewer closed, the file
    /// pressed not coming, the page moving on while it opens, the screen it
    /// was opened from leaving the window. A phone on a slow link opened
    /// a viewer for every tap made while a file came (0.36.2 and earlier).
    private(set) static var current: ShellPreview?

    /// No more than this many files are fetched for one look: those nearest
    /// the one pressed.
    static let most = 40

    private(set) var phase: Phase = .opening
    private let folder: URL
    private var files: [URL] = []
    /// Where each fetched file's picture stands in the page.
    private var frames: [URL: CGRect] = [:]
    private weak var page: WKWebView?
    /// The page has moved on since the tap: its places are not the files'.
    private var pageMoved = false
    private var work: Task<Void, Never>?
    private var ring: ShellPreviewRing?
    private var watcher: Watcher?
    #if os(iOS)
    private var viewer: ShellPictureViewer?
    #else
    private var chain: Responder?
    private var closing: NSObjectProtocol?
    #endif

    private init(folder: URL, page: WKWebView) {
        self.folder = folder
        self.page = page
    }

    /// What the screen says to a challenge from its own origin
    /// (`ShellScreen.answer`): the same certificate the page is trusted with.
    typealias Answer = @MainActor (URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?)

    /// Show `urls` (already known to be the app's own), opened at `index`.
    /// `drawn` are those whose link holds a picture the page has loaded, at
    /// its place in `frames`. Says whether a look began: none does while
    /// another is opening or open (on a Mac, whose one panel shows what it
    /// is given, an open one gives way to the new one).
    ///
    /// On an iPhone or iPad the viewer opens at once, with the picture the
    /// page drew for the link, and the file takes its place when it is in
    /// (`ShellPictureViewer`); one that is not a picture then goes to Quick
    /// Look. Nothing is drawn over the page: the viewer's own corner is the
    /// one sign of a file on its way, and closing it stops the file. On a
    /// Mac the panel opens once the file is in, a ring over the picture
    /// meanwhile; if it does not come, nothing opens.
    ///
    /// Each is fetched by the page's own web view (`WKDownload`), so it goes
    /// as the page's requests do: with its cookies, its server's certificate
    /// answered by `answer` as the page's is (a server known by its pinned
    /// key, `ShellConfiguration.trustServer`), and under the app's allowance
    /// for web content. A URLSession of its own had none of that: a server
    /// with its own certificate, reached anywhere but the local network,
    /// refused every file and nothing opened (0.34.0).
    @discardableResult
    static func show(_ urls: [URL], at index: Int, frames: [URL: CGRect] = [:], drawn: Set<URL> = [],
                     from webView: WKWebView, answer: Answer? = nil) -> Bool {
        guard urls.indices.contains(index) else { return false }
        if let current {
            #if os(macOS)
            guard current.phase == .open else { return false }
            current.close()
            #else
            return false
            #endif
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("preview-" + UUID().uuidString, isDirectory: true)
        let preview = ShellPreview(folder: folder, page: webView)
        current = preview
        preview.watch(webView)
        let (wanted, pressed) = nearest(urls, to: index)
        preview.work = Task { @MainActor in
            #if os(iOS)
            await preview.openAtOnce(wanted, at: pressed, frames: frames, drawn: drawn,
                                     from: webView, answer: answer)
            #else
            await preview.openFiles(wanted, at: pressed, frames: frames, from: webView, answer: answer)
            #endif
        }
        return true
    }

    /// The page `webView` shows has moved on (a new document, or a live
    /// navigation): a look from it still opening is let go, and an open one
    /// no longer goes back into the page's places, which are not its files'.
    static func pageMoved(_ webView: WKWebView) {
        guard let current, current.page === webView else { return }
        if current.phase == .opening { return current.close() }
        current.pageMoved = true
    }

    /// Fetch the pressed file with a ring over its picture, then those
    /// beside it, and show them: a Mac's way, whose panel shows only a file
    /// that is in.
    private func openFiles(_ wanted: [URL], at pressed: Int, frames: [URL: CGRect],
                           from webView: WKWebView, answer: Answer?) async {
        // The one pressed comes first, alone, with a ring over its
        // picture filling as it arrives: on a slow link the person sees
        // it coming, and nothing else shares the link with it.
        let ring = ShellPreviewRing.show(over: webView, at: frames[wanted[pressed]])
        self.ring = ring
        let first = await Fetch.file(
            wanted[pressed], by: webView,
            into: folder.appendingPathComponent(String(pressed), isDirectory: true),
            answer: answer, progress: { ring.fraction = $0 })
        ring.remove()
        guard phase == .opening, !Task.isCancelled else { return }
        guard let first else { return close() }
        // The rest come along if they are quick (a local network: every
        // one, and the viewer pages through them); the pressed one is
        // never held up for long by those that are not.
        var others = Array(wanted.indices)
        others.remove(at: pressed)
        var fetched = await Self.fetch(others.map { wanted[$0] }, from: webView, into: folder,
                                       folders: others, answer: answer, within: Self.othersWait)
        guard phase == .opening, !Task.isCancelled else { return }
        fetched[pressed] = first
        files = wanted.indices.compactMap { fetched[$0] }
        for (index, url) in wanted.enumerated() {
            if let file = fetched[index], let frame = frames[url] { self.frames[file] = frame }
        }
        present(at: files.firstIndex(of: first) ?? 0, from: webView)
    }

    /// Follow the web view out of the window: a look still opening from a
    /// screen that has gone is let go.
    private func watch(_ webView: WKWebView) {
        let watcher = Watcher()
        watcher.gone = { [weak self] in
            guard let self, self.phase == .opening else { return }
            self.close()
        }
        webView.addSubview(watcher)
        self.watcher = watcher
    }

    #if os(iOS)
    typealias PlatformView = UIView
    #else
    typealias PlatformView = NSView
    #endif

    /// An empty view in the page's web view that hears it leave the window.
    /// Hosts trade a web view (out of one, into another, in one turn of the
    /// main loop), so it is gone only if it is still out on the next turn.
    final class Watcher: PlatformView {
        var gone: (() -> Void)?

        init() {
            super.init(frame: .zero)
            isHidden = true
            #if os(iOS)
            isUserInteractionEnabled = false
            #endif
        }
        required init?(coder: NSCoder) { fatalError("not from a coder") }

        #if os(iOS)
        override func didMoveToWindow() {
            super.didMoveToWindow()
            left()
        }
        #else
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            left()
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        #endif

        private func left() {
            guard window == nil, superview != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window == nil else { return }
                self.gone?()
            }
        }
    }

    /// How long the files beside the pressed one have, once it is in.
    static var othersWait: Duration = .milliseconds(500)

    /// The stretch of `urls` around `index`, no longer than `most`, and where
    /// `index` stands in it.
    static func nearest(_ urls: [URL], to index: Int) -> ([URL], Int) {
        guard urls.count > most else { return (urls, index) }
        let from = min(max(index - most / 2, 0), urls.count - most)
        return (Array(urls[from..<from + most]), index - from)
    }

    /// Every file at once, each into a folder of its own (two may share a
    /// name: `folders` names them, by default by where each stood), by where
    /// it stood in `urls`. With `within`, those not in by then are stopped
    /// and left out.
    static func fetch(_ urls: [URL], from webView: WKWebView, into folder: URL, folders: [Int]? = nil,
                      answer: Answer?, within: Duration? = nil) async -> [Int: URL] {
        let names = folders ?? Array(urls.indices)
        let all = Task { @MainActor in
            await withTaskGroup(of: (Int, URL?).self) { group in
                for (index, url) in urls.enumerated() {
                    let own = folder.appendingPathComponent(String(names[index]), isDirectory: true)
                    group.addTask { @MainActor in
                        (names[index], await Fetch.file(url, by: webView, into: own, answer: answer))
                    }
                }
                var found: [Int: URL] = [:]
                for await (index, file) in group { if let file { found[index] = file } }
                return found
            }
        }
        if let within {
            Task { @MainActor in
                try? await Task.sleep(for: within)
                all.cancel()
            }
        }
        // A look closed while they come stops them.
        return await withTaskCancellationHandler { await all.value } onCancel: { all.cancel() }
    }

    /// One file, downloaded by the page's web view. Only a 200 is kept: a
    /// page the server sends instead (its door, an error) is not a file.
    @MainActor
    final class Fetch: NSObject, WKDownloadDelegate {
        private let folder: URL
        private let answer: Answer?
        private let progress: ((Double?) -> Void)?
        private var file: URL?
        private var done: CheckedContinuation<URL?, Never>?
        private var download: WKDownload?
        private var watching: NSKeyValueObservation?
        private var stopped = false

        private init(folder: URL, answer: Answer?, progress: ((Double?) -> Void)?) {
            self.folder = folder
            self.answer = answer
            self.progress = progress
        }

        /// The file, or nil. `progress` hears how much of it is in, 0 to 1,
        /// or nil while its size is not known. A task cancelled stops it.
        static func file(_ url: URL, by webView: WKWebView, into folder: URL, answer: Answer?,
                         progress: ((Double?) -> Void)? = nil) async -> URL? {
            let fetch = Fetch(folder: folder, answer: answer, progress: progress)
            return await withTaskCancellationHandler {
                await withCheckedContinuation { done in
                    fetch.done = done
                    if Task.isCancelled { return fetch.finish(nil) }
                    webView.startDownload(using: URLRequest(url: url)) { download in
                        download.delegate = fetch
                        fetch.started(download)
                    }
                }
            } onCancel: {
                Task { @MainActor in fetch.stop() }
            }
        }

        private func started(_ download: WKDownload) {
            self.download = download
            if stopped { return download.cancel(nil) }
            guard let progress else { return }
            watching = download.progress.observe(\.fractionCompleted) { seen, _ in
                let known = seen.totalUnitCount > 0
                let fraction = seen.fractionCompleted
                Task { @MainActor in progress(known ? fraction : nil) }
            }
        }

        private func stop() {
            stopped = true
            download?.cancel(nil)
            finish(nil)
        }

        func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                      suggestedFilename: String) async -> URL? {
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                finish(nil)
                return nil
            }
            do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            catch { finish(nil); return nil }
            let file = folder.appendingPathComponent(ShellScreen.fileName(suggestedFilename, type: response.mimeType))
            self.file = file
            return file
        }

        func download(_ download: WKDownload, respondTo challenge: URLAuthenticationChallenge)
            async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            await answer?(challenge) ?? (.performDefaultHandling, nil)
        }

        func downloadDidFinish(_ download: WKDownload) { finish(file) }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) { finish(nil) }

        private func finish(_ file: URL?) {
            watching = nil
            guard let done else { return }
            self.done = nil
            done.resume(returning: file)
        }
    }

    /// The end of a look, whichever way it ended: what is on its way is
    /// stopped, its folder goes and another look can begin.
    func close() {
        guard phase != .closed else { return }
        phase = .closed
        work?.cancel()
        work = nil
        ring?.remove()
        ring = nil
        watcher?.removeFromSuperview()
        watcher = nil
        #if os(iOS)
        viewer = nil
        #else
        if let closing { NotificationCenter.default.removeObserver(closing) }
        closing = nil
        if let chain, let window = chain.window, window.nextResponder === chain {
            window.nextResponder = chain.nextResponder
        }
        chain = nil
        if let panel = QLPreviewPanel.shared(), panel.dataSource === self {
            panel.dataSource = nil
            panel.delegate = nil
        }
        #endif
        try? FileManager.default.removeItem(at: folder)
        if Self.current === self { Self.current = nil }
    }
}

#if os(iOS)
extension ShellPreview: QLPreviewControllerDataSource, @preconcurrency QLPreviewControllerDelegate {
    /// The viewer opens at once with the picture the page drew for the link
    /// (or none), and the file comes in behind it. The neighbours follow as
    /// they always have, and join the row once in. A file that is not a
    /// picture (a PDF) goes to Quick Look, in the viewer's place, once in.
    ///
    /// The page's picture is a snapshot of its place in the web view
    /// (`takeSnapshot`): WebKit draws it from what it already has, so it is
    /// there on a link that is slow or gone, and it is what the person
    /// tapped, cropped as the page cropped it. Reading the picture's own
    /// address again would be another request on that same link, and its
    /// bytes are the page's process's, not the app's.
    fileprivate func openAtOnce(_ wanted: [URL], at pressed: Int, frames: [URL: CGRect], drawn: Set<URL>,
                                 from webView: WKWebView, answer: Answer?) async {
        let url = wanted[pressed]
        let frame = frames[url]
        let seen = drawn.contains(url) ? await Self.snapshot(of: frame, in: webView) : nil
        guard phase == .opening, !Task.isCancelled else { return }
        // It grows out of the part the person saw, and goes back there.
        let picture = ShellPictureViewer.Picture(drawn: seen?.0, frame: seen?.1 ?? frame)
        let viewer = ShellPictureViewer(pictures: [picture], at: 0) { [weak self] in self?.place(of: $0.frame) }
        viewer.onClose = { [weak self] in self?.close() }
        guard let top = Self.top(of: webView) else { return close() }
        self.viewer = viewer
        phase = .open
        watcher?.removeFromSuperview()
        watcher = nil
        top.present(viewer, animated: false)
        // UIKit can refuse (something else on its way in or out): then
        // there is no viewer to close, and the look ends here.
        guard top.presentedViewController === viewer else { return close() }

        let first = await Fetch.file(
            url, by: webView, into: folder.appendingPathComponent(String(pressed), isDirectory: true),
            answer: answer, progress: { [weak viewer] in viewer?.progress($0, of: picture) })
        guard phase == .open, !Task.isCancelled else { return }
        guard let first else { return viewer.failed(picture) }
        guard Self.isPicture(first) else {
            // Not a picture: it and the rest go to Quick Look in the
            // viewer's place.
            return await instead(of: viewer, first, wanted, at: pressed, frames: frames,
                                 from: webView, answer: answer)
        }
        viewer.arrived(first, for: picture)

        var others = Array(wanted.indices)
        others.remove(at: pressed)
        let fetched = await Self.fetch(others.map { wanted[$0] }, from: webView, into: folder,
                                       folders: others, answer: answer, within: Self.othersWait)
        guard phase == .open, !Task.isCancelled else { return }
        // Only pictures join a row of pictures.
        func row(_ range: Range<Int>) -> [ShellPictureViewer.Picture] {
            range.compactMap { index in
                guard let file = fetched[index], Self.isPicture(file) else { return nil }
                return ShellPictureViewer.Picture(file: file, frame: frames[wanted[index]])
            }
        }
        viewer.add(before: row(0..<pressed), after: row(pressed + 1..<wanted.count))
    }

    /// The pressed file was not a picture: Quick Look shows it and the files
    /// beside it.
    private func instead(of viewer: ShellPictureViewer, _ first: URL, _ wanted: [URL], at pressed: Int,
                         frames: [URL: CGRect], from webView: WKWebView, answer: Answer?) async {
        var others = Array(wanted.indices)
        others.remove(at: pressed)
        var fetched = await Self.fetch(others.map { wanted[$0] }, from: webView, into: folder,
                                       folders: others, answer: answer, within: Self.othersWait)
        guard phase == .open, !Task.isCancelled else { return }
        fetched[pressed] = first
        files = wanted.indices.compactMap { fetched[$0] }
        for (index, url) in wanted.enumerated() {
            if let file = fetched[index], let frame = frames[url] { self.frames[file] = frame }
        }
        viewer.onClose = nil
        self.viewer = nil
        let at = files.firstIndex(of: first) ?? 0
        guard let presenting = viewer.presentingViewController else { return close() }
        presenting.dismiss(animated: false) { [weak self] in
            guard let self, self.phase == .open else { return }
            self.quickLook(at: at, from: presenting)
        }
    }

    /// The part of the page's picture in sight, as it is drawn in `frame`
    /// of `webView`, and where that part stands. WebKit draws only what is
    /// in sight: a picture half off the screen is the half the person saw.
    static func snapshot(of frame: CGRect?, in webView: WKWebView) async -> (UIImage, CGRect)? {
        guard let frame, webView.window != nil else { return nil }
        let inSight = frame.intersection(webView.bounds)
        guard !inSight.isNull, inSight.width >= 1, inSight.height >= 1 else { return nil }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = inSight
        guard let image = try? await webView.takeSnapshot(configuration: configuration) else { return nil }
        return (image, inSight)
    }

    private static func top(of webView: WKWebView) -> UIViewController? {
        guard var top = webView.window?.rootViewController else { return nil }
        while let over = top.presentedViewController { top = over }
        return top
    }

    private func present(at index: Int, from webView: WKWebView) {
        guard let top = Self.top(of: webView) else { return close() }
        phase = .open
        watcher?.removeFromSuperview()
        watcher = nil
        // Pictures get the viewer that pages, zooms and drags down the way
        // Photos does; anything else, Quick Look.
        if files.allSatisfy(Self.isPicture) {
            let pictures = files.map { ShellPictureViewer.Picture(file: $0, frame: frames[$0]) }
            let viewer = ShellPictureViewer(pictures: pictures, at: index) { [weak self] in
                self?.place(of: $0.frame)
            }
            viewer.onClose = { [weak self] in self?.close() }
            self.viewer = viewer
            top.present(viewer, animated: false)
            if top.presentedViewController !== viewer { close() }
            return
        }
        quickLook(at: index, from: top)
    }

    private func quickLook(at index: Int, from top: UIViewController) {
        let viewer = QLPreviewController()
        viewer.dataSource = self
        viewer.delegate = self
        viewer.currentPreviewItemIndex = index
        top.present(viewer, animated: true)
        if top.presentedViewController !== viewer { close() }
    }

    static func isPicture(_ file: URL) -> Bool {
        UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) ?? false
    }

    /// Where a picture that stood at `frame` in the page stands, in the
    /// window, while it is in sight there and the page has not moved on.
    private func place(of frame: CGRect?) -> CGRect? {
        guard !pageMoved, let page, let frame, page.window != nil, page.bounds.intersects(frame) else { return nil }
        return page.convert(frame, to: nil)
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { files.count }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        files[index] as NSURL
    }

    func previewControllerDidDismiss(_ controller: QLPreviewController) { close() }

    // The picture's own place in the page: with it the system opens the
    // viewer out of the picture, and a flick down sends it back there, as
    // Photos and Messages do.
    func previewController(
        _ controller: QLPreviewController, frameFor item: QLPreviewItem,
        inSourceView view: AutoreleasingUnsafeMutablePointer<UIView?>
    ) -> CGRect {
        guard !pageMoved, let page, let file = item.previewItemURL, let frame = frames[file],
              page.bounds.intersects(frame) else { return .zero }
        view.pointee = page
        return frame
    }
}
#else
extension ShellPreview: @preconcurrency QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    /// Stands in the window's chain of responders, after the window, which
    /// is where the panel looks for whoever says what it shows.
    final class Responder: NSResponder {
        weak var preview: ShellPreview?
        weak var window: NSWindow?

        override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { preview != nil }

        override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
            panel.dataSource = preview
            panel.delegate = preview
        }

        // The panel is kept showing what it shows when another window comes
        // to the front; the files go when the panel closes.
        override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {}
    }

    private func present(at index: Int, from webView: WKWebView) {
        guard let panel = QLPreviewPanel.shared() else { return close() }
        phase = .open
        watcher?.removeFromSuperview()
        watcher = nil
        if let window = webView.window {
            let chain = Responder()
            chain.preview = self
            chain.window = window
            chain.nextResponder = window.nextResponder
            window.nextResponder = chain
            self.chain = chain
        }
        closing = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: panel, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.close() }
        }
        panel.makeKeyAndOrderFront(nil)
        panel.updateController()
        // Whoever the panel found, these are the files it was opened for.
        if panel.dataSource !== self {
            panel.dataSource = self
            panel.delegate = self
        }
        panel.reloadData()
        panel.currentPreviewItemIndex = index
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { files.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        files.indices.contains(index) ? files[index] as NSURL : nil
    }
}
#endif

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
/// session into a folder of their own and handed to Quick Look, which is the
/// system's viewer: it moves between them, makes one larger, shares one and
/// (on a Mac) opens one in the app that owns it. Nothing of that is drawn or
/// imitated by the page.
///
/// One is shown at a time. The folder goes when it is closed.
@MainActor
final class ShellPreview: NSObject {
    /// The one on screen, kept while it is.
    private static var showing: ShellPreview?

    /// No more than this many files are fetched for one look: those nearest
    /// the one pressed.
    static let most = 40

    private let folder: URL
    private var files: [URL] = []
    /// Where each fetched file's picture stands in the page.
    private var frames: [URL: CGRect] = [:]
    private weak var page: WKWebView?
    #if os(macOS)
    private var chain: Responder?
    private var closing: NSObjectProtocol?
    #endif

    private init(folder: URL) { self.folder = folder }

    /// What the screen says to a challenge from its own origin
    /// (`ShellScreen.answer`): the same certificate the page is trusted with.
    typealias Answer = @MainActor (URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?)

    /// Fetch `urls` (already known to be the app's own) and show them, opened
    /// at `index`. A file that does not come is left out; if the one pressed
    /// does not come, nothing is shown.
    ///
    /// Each is fetched by the page's own web view (`WKDownload`), so it goes
    /// as the page's requests do: with its cookies, its server's certificate
    /// answered by `answer` as the page's is (a server known by its pinned
    /// key, `ShellConfiguration.trustServer`), and under the app's allowance
    /// for web content. A URLSession of its own had none of that: a server
    /// with its own certificate, reached anywhere but the local network,
    /// refused every file and nothing opened (0.34.0).
    static func show(_ urls: [URL], at index: Int, frames: [URL: CGRect] = [:], from webView: WKWebView,
                     answer: Answer? = nil) {
        guard urls.indices.contains(index) else { return }
        let (wanted, pressed) = nearest(urls, to: index)
        Task { @MainActor in
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("preview-" + UUID().uuidString, isDirectory: true)
            // The one pressed comes first, alone, with a ring over its
            // picture filling as it arrives: on a slow link the person sees
            // it coming, and nothing else shares the link with it.
            let ring = ShellPreviewRing.show(over: webView, at: frames[wanted[pressed]])
            let first = await Fetch.file(
                wanted[pressed], by: webView,
                into: folder.appendingPathComponent(String(pressed), isDirectory: true),
                answer: answer, progress: { ring.fraction = $0 })
            ring.remove()
            guard let first else {
                try? FileManager.default.removeItem(at: folder)
                return
            }
            // The rest come along if they are quick (a local network: every
            // one, and the viewer pages through them); the pressed one is
            // never held up for long by those that are not.
            var others = Array(wanted.indices)
            others.remove(at: pressed)
            var fetched = await fetch(others.map { wanted[$0] }, from: webView, into: folder,
                                      folders: others, answer: answer, within: Self.othersWait)
            fetched[pressed] = first
            let preview = ShellPreview(folder: folder)
            preview.files = wanted.indices.compactMap { fetched[$0] }
            preview.page = webView
            for (index, url) in wanted.enumerated() {
                if let file = fetched[index], let frame = frames[url] { preview.frames[file] = frame }
            }
            showing?.close()
            showing = preview
            preview.present(at: preview.files.firstIndex(of: first) ?? 0, from: webView)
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
        return await all.value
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

    private func close() {
        #if os(macOS)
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
        if Self.showing === self { Self.showing = nil }
    }
}

#if os(iOS)
extension ShellPreview: QLPreviewControllerDataSource, @preconcurrency QLPreviewControllerDelegate {
    private func present(at index: Int, from webView: WKWebView) {
        guard var top = webView.window?.rootViewController else { return close() }
        while let over = top.presentedViewController { top = over }
        // Pictures get the viewer that pages, zooms and drags down the way
        // Photos does; anything else, Quick Look.
        if files.allSatisfy(Self.isPicture) {
            let viewer = ShellPictureViewer(pictures: files, at: index) { [weak self] at in
                self?.place(of: at)
            }
            viewer.onClose = { [weak self] in self?.close() }
            top.present(viewer, animated: false)
            return
        }
        let viewer = QLPreviewController()
        viewer.dataSource = self
        viewer.delegate = self
        viewer.currentPreviewItemIndex = index
        top.present(viewer, animated: true)
    }

    static func isPicture(_ file: URL) -> Bool {
        UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) ?? false
    }

    /// Where file `at`'s picture stands, in the window, while it is in sight.
    private func place(of at: Int) -> CGRect? {
        guard let page, files.indices.contains(at), let frame = frames[files[at]],
              page.bounds.intersects(frame) else { return nil }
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
        guard let page, let file = item.previewItemURL, let frame = frames[file],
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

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
    /// does not come, nothing is shown. `answer` meets the server's
    /// challenges as the page's web view does: a server known by its pinned
    /// certificate (`ShellConfiguration.trustServer`) is trusted here too.
    static func show(_ urls: [URL], at index: Int, frames: [URL: CGRect] = [:], from webView: WKWebView,
                     answer: Answer? = nil) {
        guard urls.indices.contains(index) else { return }
        let (wanted, pressed) = nearest(urls, to: index)
        Task { @MainActor in
            let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("preview-" + UUID().uuidString, isDirectory: true)
            let fetched = await fetch(wanted, cookies: cookies, into: folder, answer: answer)
            guard let first = fetched[pressed] else {
                try? FileManager.default.removeItem(at: folder)
                return
            }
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

    /// The stretch of `urls` around `index`, no longer than `most`, and where
    /// `index` stands in it.
    static func nearest(_ urls: [URL], to index: Int) -> ([URL], Int) {
        guard urls.count > most else { return (urls, index) }
        let from = min(max(index - most / 2, 0), urls.count - most)
        return (Array(urls[from..<from + most]), index - from)
    }

    /// The cookies a request to `url` carries, of those the page's store holds.
    static func cookies(_ all: [HTTPCookie], for url: URL) -> [HTTPCookie] {
        guard let host = url.host?.lowercased() else { return [] }
        let path = url.path.isEmpty ? "/" : url.path
        return all.filter { cookie in
            let domain = cookie.domain.lowercased()
            let bare = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
            let hostFits = host == bare || (domain.hasPrefix(".") && host.hasSuffix("." + bare))
            let pathFits = path == cookie.path || path.hasPrefix(cookie.path.hasSuffix("/") ? cookie.path : cookie.path + "/")
                || cookie.path == "/"
            return hostFits && pathFits && (!cookie.isSecure || url.scheme == "https")
        }
    }

    /// A download's challenges, answered by the screen.
    final class Trust: NSObject, URLSessionDelegate, @unchecked Sendable {
        let answer: Answer
        init(_ answer: @escaping Answer) { self.answer = answer }

        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge)
            async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            await answer(challenge)
        }
    }

    static func fetch(_ urls: [URL], cookies: [HTTPCookie], into folder: URL,
                      answer: Answer? = nil) async -> [Int: URL] {
        // Without the screen's answer a server with its own certificate
        // refuses every download, and nothing is shown.
        let session = URLSession(configuration: .ephemeral, delegate: answer.map(Trust.init), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return await withTaskGroup(of: (Int, URL?).self) { group in
            for (index, url) in urls.enumerated() {
                var request = URLRequest(url: url)
                for (field, value) in HTTPCookie.requestHeaderFields(with: Self.cookies(cookies, for: url)) {
                    request.setValue(value, forHTTPHeaderField: field)
                }
                group.addTask {
                    guard let (temporary, response) = try? await session.download(for: request),
                          let http = response as? HTTPURLResponse, http.statusCode == 200
                    else { return (index, nil) }
                    // Each in a folder of its own: two files may share a name.
                    let own = folder.appendingPathComponent(String(index), isDirectory: true)
                    let name = await ShellScreen.fileName(
                        response.suggestedFilename ?? url.lastPathComponent, type: response.mimeType)
                    let file = own.appendingPathComponent(name)
                    do {
                        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
                        try FileManager.default.moveItem(at: temporary, to: file)
                        return (index, file)
                    } catch { return (index, nil) }
                }
            }
            var found: [Int: URL] = [:]
            for await (index, file) in group { if let file { found[index] = file } }
            return found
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

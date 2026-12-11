import SwiftUI
import WebKit

/// A file to look at on its way (`ShellPreview`): a ring over the picture
/// pressed, filling as the file comes in, or turning while its size is not
/// known. It stands only once the fetch has taken a moment, so a file that
/// comes at once never flashes one; it goes when the fetch ends either way.
@MainActor
final class ShellPreviewRing {
    /// How long a fetch goes before the ring is shown.
    static var delay: Duration = .milliseconds(250)
    static let size: CGFloat = 44

    /// How much is in, 0 to 1, or nil while the size is not known.
    var fraction: Double? {
        didSet { model.fraction = fraction }
    }

    private let model = Model()
    private var view: PlatformView?
    private var gone = false

    final class Model: ObservableObject {
        @Published var fraction: Double?
    }

    /// A ring for a fetch starting now, over `frame` of `webView` (the
    /// picture pressed, in the web view's own coordinates), or its middle.
    static func show(over webView: WKWebView, at frame: CGRect?) -> ShellPreviewRing {
        let ring = ShellPreviewRing()
        Task { @MainActor [weak ring, weak webView] in
            try? await Task.sleep(for: delay)
            guard let ring, let webView, !ring.gone else { return }
            ring.place(over: webView, at: frame)
        }
        return ring
    }

    func remove() {
        gone = true
        view?.removeFromSuperview()
        view = nil
    }

    var isShown: Bool { view != nil }

    private func place(over webView: WKWebView, at frame: CGRect?) {
        let bounds = webView.bounds
        let target = frame.flatMap { bounds.intersects($0) ? $0.intersection(bounds) : nil } ?? bounds
        let side = Self.size
        let hosting = Hosting(rootView: RingView(model: model))
        hosting.frame = CGRect(x: target.midX - side / 2, y: target.midY - side / 2, width: side, height: side)
        #if os(iOS)
        hosting.backgroundColor = .clear
        hosting.isUserInteractionEnabled = false
        #endif
        webView.addSubview(hosting)
        view = hosting
    }

    #if os(iOS)
    typealias PlatformView = UIView
    /// A hosting view that takes no touches: the page under it stays the
    /// page's.
    final class Hosting: UIView {
        init(rootView: RingView) {
            super.init(frame: .zero)
            let host = UIHostingController(rootView: rootView)
            host.view.backgroundColor = .clear
            host.view.frame = bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(host.view)
            controller = host
        }
        private var controller: UIHostingController<RingView>?
        required init?(coder: NSCoder) { fatalError("not from a coder") }
    }
    #else
    typealias PlatformView = NSView
    final class Hosting: NSHostingView<RingView> {
        // Clicks go through to the page.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    #endif

    struct RingView: View {
        @ObservedObject var model: Model

        var body: some View {
            ZStack {
                Circle().fill(.ultraThinMaterial)
                Circle().fill(Color.black.opacity(0.35))
                if let fraction = model.fraction {
                    Circle()
                        .stroke(Color.white.opacity(0.3), lineWidth: 3)
                        .padding(9)
                    Circle()
                        .trim(from: 0, to: max(min(fraction, 1), 0.02))
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(9)
                        .animation(.linear(duration: 0.15), value: fraction)
                } else {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                        .tint(.white)
                }
            }
            .frame(width: ShellPreviewRing.size, height: ShellPreviewRing.size)
            .accessibilityElement()
            .accessibilityLabel("Opening")
            .accessibilityValue(model.fraction.map { "\(Int($0 * 100)) percent" } ?? "")
        }
    }
}

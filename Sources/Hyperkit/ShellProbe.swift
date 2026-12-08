import Foundation
import WebKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// How a screen's frames went over a stretch of time: what a person feels as
/// "smooth" or "dragging", in numbers an agent can act on.
public struct FrameStats: Codable, Equatable, Sendable {
    /// Frames drawn.
    public var frames: Int
    /// Frames a second over the stretch measured.
    public var fps: Double
    /// The frame the display expects, in milliseconds (8.3 at 120 Hz).
    public var expectedMs: Double
    /// The 95th percentile frame, in milliseconds.
    public var p95Ms: Double
    /// The longest frame, in milliseconds.
    public var maxMs: Double
    /// Frames that took at least twice what the display expects.
    public var hitches: Int
    /// Milliseconds a second spent late (Apple's hitch time ratio): under 5
    /// is good, over 10 is felt.
    public var hitchMsPerSecond: Double

    /// The stats of a run of frame intervals (seconds), on a display whose
    /// frame is `expected` seconds. Nil with no frames.
    public static func from(intervals: [Double], expected: Double) -> FrameStats? {
        from(intervals: intervals, expecteds: Array(repeating: expected, count: intervals.count))
    }

    /// The same, each frame judged by the frame the display promised for it
    /// (`expecteds[i]`). A ProMotion screen runs at 120 Hz only while
    /// something moves and drops to 60 or less when nothing does; judged
    /// against its fastest frame, every frame of a still page was "late".
    /// `expectedMs` is the median promised frame.
    public static func from(intervals: [Double], expecteds: [Double]) -> FrameStats? {
        let pairs = zip(intervals, expecteds).filter { $0.1 > 0 }
        guard !pairs.isEmpty else { return nil }
        let gaps = pairs.map(\.0)
        let total = gaps.reduce(0, +)
        let sorted = gaps.sorted()
        let promised = pairs.map(\.1).sorted()
        let p95 = sorted[min(sorted.count - 1, Int((Double(sorted.count) * 0.95).rounded(.down)))]
        let late = pairs.reduce(0) { $0 + max(0, $1.0 - $1.1) }
        return FrameStats(
            frames: gaps.count,
            fps: total > 0 ? Double(gaps.count) / total : 0,
            expectedMs: promised[promised.count / 2] * 1000,
            p95Ms: p95 * 1000,
            maxMs: (sorted.last ?? 0) * 1000,
            hitches: pairs.filter { $0.0 >= $0.1 * 2 }.count,
            hitchMsPerSecond: total > 0 ? late * 1000 / total : 0
        )
    }
}

/// What the app adds to a page's report: the frames it drew while the
/// screen was on show, and how the device is coping.
public struct NativeProbeReport: Codable, Equatable, Sendable {
    public var frames: FrameStats?
    /// Frames while the screen's own scroll view moved (a page that scrolls
    /// an inner element shows its scrolling in the page's own frames).
    public var scrolling: FrameStats?
    /// `nominal`, `fair`, `serious` or `critical`: a hot phone slows down.
    public var thermal: String
    /// Memory warnings since the last report.
    public var memoryWarnings: Int
    /// The platform: `ios` or `macos`.
    public var platform: String
}

/// A screen's performance probe (protocol: "How a screen performs"). Runs
/// only while the page declares `<meta name="shell:probe">` and the screen
/// is on show; every ten seconds it hands the page its native numbers, and
/// the page's own script (`ShellProbe.script`) adds what it sees in the DOM
/// and sends the report to the path the page named.
@MainActor
final class ShellProbe: NSObject {
    /// How often the page is handed the app's numbers (a test shortens it).
    static var interval: TimeInterval = 10
    /// For the contract tests: a screen in a window nobody can see (a test
    /// runner, a locked Mac) is taken as on show.
    static var onShowOverride: Bool?

    private weak var webView: WKWebView?
    private var timer: Timer?
    private var intervals: [Double] = []
    private var scrollIntervals: [Double] = []
    private var lastTimestamp: CFTimeInterval = 0
    /// The frame the display promised at the last callback (its rate then),
    /// and what each gap was promised.
    private var promised: Double = 1.0 / 60
    private var expecteds: [Double] = []
    private var scrollExpecteds: [Double] = []
    private var memoryWarnings = 0
    private var observer: NSObjectProtocol?
    private var link: CADisplayLink?

    init(webView: WKWebView) {
        self.webView = webView
        super.init()
        #if os(iOS)
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.memoryWarnings += 1 } }
        #endif
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        startLink()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        link?.invalidate()
        link = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    private func startLink() {
        guard link == nil, let webView else { return }
        #if os(iOS)
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        #else
        let link = webView.displayLink(target: self, selector: #selector(frame(_:)))
        #endif
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// On show: in a window, drawn (a warm screen waits off to the side at
    /// almost no opacity), and the app in front.
    private var onShow: Bool {
        if let onShowOverride = Self.onShowOverride { return onShowOverride && webView?.window != nil }
        guard let webView, let window = webView.window else { return false }
        #if os(iOS)
        return !webView.isHidden && webView.alpha > 0.5
            && UIApplication.shared.applicationState == .active && !window.isHidden
        #else
        return window.isVisible && window.occlusionState.contains(.visible) && !webView.isHiddenOrHasHiddenAncestor
        #endif
    }

    @objc private func frame(_ link: CADisplayLink) {
        // The screen is gone: nothing left to measure (the link holds its
        // target, so it is stopped here, not left running).
        guard webView != nil else { stop(); return }
        let now = link.timestamp
        defer { lastTimestamp = now }
        guard onShow else { lastTimestamp = 0; return }
        // What this gap was promised: the frame at the rate the display ran
        // at when the last frame went (`targetTimestamp - timestamp`), not
        // its fastest. Then this frame's promise, for the next gap.
        let wasPromised = promised
        let next = link.targetTimestamp - link.timestamp
        promised = next > 0 ? next : (link.duration > 0 ? link.duration : promised)
        guard lastTimestamp > 0 else { return }
        let gap = now - lastTimestamp
        // A gap over a second is the app pausing (a sheet over it, the
        // screen locked), not a frame.
        guard gap < 1 else { return }
        intervals.append(gap)
        expecteds.append(wasPromised)
        #if os(iOS)
        if let scroll = webView?.scrollView, scroll.isDragging || scroll.isDecelerating {
            scrollIntervals.append(gap)
            scrollExpecteds.append(wasPromised)
        }
        #endif
    }

    private func tick() {
        guard onShow, let webView else {
            intervals.removeAll()
            scrollIntervals.removeAll()
            expecteds.removeAll()
            scrollExpecteds.removeAll()
            return
        }
        let report = NativeProbeReport(
            frames: FrameStats.from(intervals: intervals, expecteds: expecteds),
            scrolling: FrameStats.from(intervals: scrollIntervals, expecteds: scrollExpecteds),
            thermal: Self.thermal(ProcessInfo.processInfo.thermalState),
            memoryWarnings: memoryWarnings,
            platform: {
                #if os(iOS)
                "ios"
                #else
                "macos"
                #endif
            }()
        )
        intervals.removeAll()
        scrollIntervals.removeAll()
        expecteds.removeAll()
        scrollExpecteds.removeAll()
        memoryWarnings = 0
        guard let data = try? JSONEncoder().encode(report),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.__shellProbe && window.__shellProbe.report(\(json));")
    }

    static func thermal(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }

    /// The page's half, injected into every document. It does nothing on a
    /// page with no `<meta name="shell:probe">`. On one that has it, it
    /// counts DOM changes by the nearest element with an id, times frames
    /// while the page scrolls (never otherwise: a frame loop that never
    /// stops keeps a phone drawing and warm), and on each native report
    /// adds what it finds in the DOM, ranks the page's hotspots, and sends
    /// one JSON report to the declared path with `sendBeacon` (the page's
    /// own origin and cookies). `shell:probe-heat` set to `on` draws the
    /// hotspots over the page.
    static let script = """
    (function() {
      if (window.__shellProbe) { return; }
      function meta(name) {
        var m = document.querySelector('meta[name="' + name + '"]');
        return m && m.getAttribute("content");
      }
      var changes = new Map(), changeTotal = 0, since = performance.now();
      var gaps = [], last = 0, rolling = false, quietAt = 0, observer = null, lastNative = null;
      function owner(node) {
        var el = node && node.nodeType === 1 ? node : node && node.parentElement;
        while (el && !el.id && el !== document.body) { el = el.parentElement; }
        return el || document.body;
      }
      function start() {
        if (observer || !meta("shell:probe")) { return; }
        observer = new MutationObserver(function(records) {
          for (var i = 0; i < records.length; i++) {
            var o = owner(records[i].target);
            changes.set(o, (changes.get(o) || 0) + 1);
            changeTotal++;
          }
        });
        observer.observe(document.documentElement, {subtree: true, childList: true, characterData: true, attributes: true});
        document.addEventListener("scroll", scrolled, {capture: true, passive: true});
        window.addEventListener("pagehide", function() { send(lastNative); });
      }
      function scrolled() {
        quietAt = performance.now() + 500;
        if (!rolling) { rolling = true; last = 0; requestAnimationFrame(frame); }
      }
      function frame(t) {
        if (last) { gaps.push(t - last); if (gaps.length > 4000) { gaps.shift(); } }
        last = t;
        if (t < quietAt) { requestAnimationFrame(frame); } else { rolling = false; }
      }
      function frames() {
        if (!gaps.length) { return null; }
        var sorted = gaps.slice().sort(function(a, b) { return a - b; });
        var expected = sorted[Math.floor(sorted.length / 2)];
        var total = gaps.reduce(function(a, b) { return a + b; }, 0);
        var late = gaps.reduce(function(a, g) { return a + Math.max(0, g - expected); }, 0);
        return {
          frames: gaps.length, fps: gaps.length * 1000 / total, expectedMs: expected,
          p95Ms: sorted[Math.min(sorted.length - 1, Math.floor(sorted.length * 0.95))],
          maxMs: sorted[sorted.length - 1],
          hitches: gaps.filter(function(g) { return g >= expected * 2; }).length,
          hitchMsPerSecond: late * 1000 / total
        };
      }
      function layer(style) {
        return (style.backdropFilter && style.backdropFilter !== "none") ||
          (style.webkitBackdropFilter && style.webkitBackdropFilter !== "none") ||
          (style.filter && style.filter !== "none") || style.position === "fixed" ||
          style.position === "sticky" || (style.willChange && style.willChange !== "auto");
      }
      function label(el) {
        if (el === document.body) { return "body"; }
        return el.tagName.toLowerCase() + "#" + el.id;
      }
      function snapshot(native) {
        var seconds = Math.max(0.001, (performance.now() - since) / 1000);
        var all = document.getElementsByTagName("*");
        var dpr = window.devicePixelRatio || 1, per = new Map(), oversized = [];
        var pixels = 0, images = 0, layers = [];
        function spot(o) {
          var s = per.get(o);
          if (!s) { s = {nodes: 0, pixels: 0, layers: 0}; per.set(o, s); }
          return s;
        }
        for (var i = 0; i < all.length; i++) {
          var el = all[i], s = spot(owner(el.parentElement || el));
          s.nodes++;
          if (el.tagName === "IMG" && el.complete && el.naturalWidth) {
            var px = el.naturalWidth * el.naturalHeight, shown = el.clientWidth * el.clientHeight * dpr * dpr;
            images++; pixels += px; s.pixels += px;
            if (shown > 0 && px > shown * 2 && px > 1e6) {
              oversized.push({src: el.currentSrc || el.src, natural: [el.naturalWidth, el.naturalHeight],
                shown: [el.clientWidth, el.clientHeight], times: Math.round(px / shown * 10) / 10});
            }
          }
          if (i < 3000) {
            var style = getComputedStyle(el);
            if (layer(style)) { s.layers++; if (layers.length < 20) { layers.push(label(owner(el)) + " " + el.tagName.toLowerCase()); } }
          }
        }
        var spots = [];
        per.forEach(function(s, o) {
          var perSecond = (changes.get(o) || 0) / seconds;
          var score = s.nodes / 500 + s.pixels / 2e6 + perSecond / 5 + s.layers / 2;
          var r = o.getBoundingClientRect();
          spots.push({id: label(o), nodes: s.nodes, megapixels: Math.round(s.pixels / 1e5) / 10,
            changesPerSecond: Math.round(perSecond * 10) / 10, layers: s.layers,
            score: Math.round(score * 100) / 100, onScreen: r.bottom > 0 && r.top < innerHeight,
            rect: [Math.round(r.left), Math.round(r.top), Math.round(r.width), Math.round(r.height)]});
        });
        spots.sort(function(a, b) { return b.score - a.score; });
        oversized.sort(function(a, b) { return b.times - a.times; });
        return {
          v: 1, url: location.href, at: new Date().toISOString(),
          viewport: [innerWidth, innerHeight], dpr: dpr,
          native: native || null, page: {scrolling: frames()},
          dom: {nodes: all.length, images: images, megapixels: Math.round(pixels / 1e5) / 10,
            layers: layers, changesPerSecond: Math.round(changeTotal / seconds * 10) / 10},
          hotspots: spots.slice(0, 10), oversizedImages: oversized.slice(0, 5)
        };
      }
      function heat(spots) {
        var old = document.getElementById("shell-probe-heat");
        if (old) { old.remove(); }
        if (meta("shell:probe-heat") !== "on") { return; }
        var top = spots.length ? spots[0].score : 1, box = document.createElement("div");
        box.id = "shell-probe-heat";
        box.style.cssText = "position:fixed;inset:0;pointer-events:none;z-index:2147483647";
        spots.forEach(function(s) {
          if (!s.onScreen) { return; }
          var d = document.createElement("div"), a = Math.min(0.45, 0.1 + 0.35 * s.score / top);
          d.style.cssText = "position:absolute;left:" + s.rect[0] + "px;top:" + s.rect[1] + "px;width:" + s.rect[2] +
            "px;height:" + s.rect[3] + "px;background:rgba(255,40,0," + a + ");outline:1px solid rgba(255,40,0,.8);" +
            "font:600 10px -apple-system,sans-serif;color:#fff;padding:2px;box-sizing:border-box;overflow:hidden";
          d.textContent = s.id + " · " + s.nodes + " nodes · " + s.megapixels + " MP · " + s.changesPerSecond + "/s";
          box.appendChild(d);
        });
        document.documentElement.appendChild(box);
      }
      function send(native) {
        var path = meta("shell:probe");
        if (!path) { return null; }
        try { if (new URL(path, location.href).origin !== location.origin) { return null; } } catch (e) { return null; }
        var report = snapshot(native);
        changes = new Map(); changeTotal = 0; since = performance.now(); gaps = [];
        heat(report.hotspots);
        try {
          navigator.sendBeacon(path, new Blob([JSON.stringify(report)], {type: "application/json"}));
        } catch (e) {}
        return report;
      }
      window.__shellProbe = {
        report: function(native) { lastNative = native; start(); return send(native); },
        snapshot: function() { return snapshot(lastNative); }
      };
      start();
      window.addEventListener("phx:navigate", start);
    })();
    """
}

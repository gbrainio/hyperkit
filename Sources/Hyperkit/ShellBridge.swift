import Foundation

/// The JS half of the narrow waist (interfaces doc §5): reads shell
/// declarations out of the DOM and posts `state` snapshots to native.
/// Injected at .atDocumentEnd, so it re-installs itself on every document
/// load for free — only its handshake resets, which is correct (new
/// document, new handshake).
///
/// Keyed on `phx:navigate` + a debounced MutationObserver — NOT
/// `phx:page-loading-stop`, which never fires for back/forward
/// (interfaces doc §2, trap 1).
public enum ShellBridge {
    public static let messageHandlerName = "shell"

    /// Builds the bridge script with the app's query table baked in — the
    /// declarative keys are configuration (ShellConfiguration.queries), so
    /// the script is generated per configuration, not a fixed constant.
    public static func source(queries: [String: ShellQuery]) -> String {
        let json =
            (try? JSONEncoder().encode(queries))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return template.replacingOccurrences(of: "__QUERIES__", with: json)
    }

    static let template = """
    (function() {
      if (window.__lvShell) { return; }
      window.__lvShell = true;

      var QUERIES = __QUERIES__;

      // Evaluate every configured query: candidates in order, first match
      // wins; attribute null reads textContent. Elements carrying a `media`
      // attribute only match when the media query does — the mechanism
      // behind per-scheme <meta name="theme-color" media="..."> tags,
      // evaluated generically so any query gets it for free.
      function mediaMatches(el) {
        var media = el.getAttribute && el.getAttribute("media");
        if (!media) { return true; }
        try { return window.matchMedia(media).matches; } catch (e) { return true; }
      }

      // Any-CSS-color → sRGB via canvas PIXEL READBACK. Serialization-based
      // tricks fail on Color-4 WebKit (fillStyle round-trips oklch as
      // oklch); rasterizing 1px and reading the bytes cannot — the pixel is
      // sRGB by construction. A sentinel fill detects invalid inputs.
      var colorCtx = null;
      function normalizeColor(v) {
        try {
          if (!colorCtx) {
            var cnv = document.createElement("canvas");
            cnv.width = 1; cnv.height = 1;
            colorCtx = cnv.getContext("2d", { willReadFrequently: true });
          }
          colorCtx.fillStyle = "#010203";
          colorCtx.fillStyle = v;
          colorCtx.fillRect(0, 0, 1, 1);
          var d = colorCtx.getImageData(0, 0, 1, 1).data;
          if (d[0] === 1 && d[1] === 2 && d[2] === 3 && v !== "#010203") { return null; }
          return "rgb(" + d[0] + ", " + d[1] + ", " + d[2] + ")";
        } catch (e) { return v; }
      }

      function readValues() {
        var out = {};
        for (var key in QUERIES) {
          var value = null;
          var candidates = QUERIES[key].candidates || [];
          for (var i = 0; i < candidates.length && value == null; i++) {
            var els = [];
            try { els = document.querySelectorAll(candidates[i].selector); } catch (e) {}
            for (var j = 0; j < els.length && value == null; j++) {
              if (!mediaMatches(els[j])) { continue; }
              if (candidates[i].computedStyle) {
                var computed = "";
                try { computed = getComputedStyle(els[j])[candidates[i].computedStyle] || ""; } catch (e) {}
                // Transparent computed backgrounds are "no answer", not black.
                if (computed && computed !== "transparent" && computed !== "rgba(0, 0, 0, 0)") {
                  value = computed;
                }
              } else if (candidates[i].attribute) {
                value = els[j].getAttribute(candidates[i].attribute);
              } else {
                // Collapsed as document.title is: a <title> set across
                // template lines carried a newline into the window's
                // title, past every suffix check (2026-10-23).
                value = (els[j].textContent || "").replace(/\\s+/g, " ").trim();
              }
              if (value != null && candidates[i].kind === "color") {
                value = normalizeColor(value);
              }
            }
          }
          out[key] = value;
        }
        return out;
      }

      var post = function(msg) {
        try { window.webkit.messageHandlers.shell.postMessage(msg); } catch (e) {}
      };

      // The app's tabs ([data-shell-tabs]): an id, a label, a semantic
      // icon, where it goes, whether lit.
      function readTabs() {
        var nav = document.querySelector("[data-shell-tabs]");
        if (!nav) { return []; }
        return Array.prototype.map.call(
          nav.querySelectorAll("a[data-shell-tab]"),
          function(a) {
            return {
              id: a.getAttribute("data-shell-tab"),
              // The place the phone's bar names (singular), else the
              // tab's own words.
              label: a.getAttribute("data-shell-place") || (a.textContent || "").trim(),
              icon: a.getAttribute("data-shell-icon"),
              href: a.getAttribute("href"),
              root: a.getAttribute("data-shell-root"),
              detail: a.getAttribute("data-shell-label"),
              section: a.getAttribute("data-shell-section"),
              sectionIcon: a.getAttribute("data-shell-section-icon"),
              account: a.hasAttribute("data-shell-account") ? a.getAttribute("data-shell-account") !== "false" : null,
              active: a.getAttribute("aria-selected") === "true" ||
                      a.getAttribute("aria-current") === "page"
            };
          }
        );
      }

      // `<nav data-shell-tabs="hidden">`: the tabs, declared as ever, on a
      // screen that hides the bar while it is on top (UIKit's
      // hidesBottomBarWhenPushed). Any other value is the bar as usual.
      function readTabsHidden() {
        var nav = document.querySelector("[data-shell-tabs]");
        return !!nav && nav.getAttribute("data-shell-tabs") === "hidden";
      }

      // The page's header, read the way the tabs are (design doc §5): the
      // name and its line from the header's own title stack, and every
      // control that names itself an item. Native draws the nav bar from
      // this and the web header hides under shell-native.
      // The header's own title or line: not one of a menu's items, which
      // mark their words the same way.
      function ownMark(h, selector) {
        var all = h.querySelectorAll(selector);
        for (var i = 0; i < all.length; i++) {
          if (!all[i].closest("[data-shell-menu]")) { return all[i]; }
        }
        return null;
      }

      function readHeader() {
        var h = document.querySelector('[data-shell-chrome="header"]');
        if (!h) { return null; }
        // The title element (data-shell-title) and its line
        // (data-shell-subtitle); GBrain's [data-scope-name] and
        // [data-scope-sub] are read the same way, as legacy.
        var name = ownMark(h, "[data-shell-title]") || h.querySelector("[data-scope-name]");
        var sub = ownMark(h, "[data-shell-subtitle]") || h.querySelector("[data-scope-sub]");
        var items = Array.prototype.map.call(
          h.querySelectorAll("[data-shell-item]"),
          function(a) {
            return {
              id: a.getAttribute("data-shell-item"),
              label: a.getAttribute("data-shell-label") || a.getAttribute("aria-label") || (a.textContent || "").trim(),
              icon: a.getAttribute("data-shell-icon"),
              href: a.getAttribute("href"),
              toolbar: a.hasAttribute("data-shell-toolbar") ? true : null,
              wideOnly: a.getAttribute("data-shell-toolbar") === "only" ? true : null
            };
          }
        );
        // The sidebar's own fold stands in the rail, not the header: one
        // item the bar may take from anywhere.
        var fold = document.querySelector('[data-shell-item="sidebar"]');
        if (fold) {
          items.push({ id: "sidebar", label: fold.getAttribute("aria-label") || "Sidebar", icon: "sidebar", href: null });
        }
        // The trailing column's fold, the same way.
        var side = document.querySelector('[data-shell-item="inspector"]');
        if (side) {
          items.push({ id: "inspector", label: side.getAttribute("aria-label") || "Inspector", icon: "inspector", href: null });
        }
        // A title that is (or holds) a link leads somewhere: the bar's
        // title becomes a button that clicks it.
        var titleLink = name && name.matches("[data-shell-title]")
          ? (name.closest("a[href]") || name.querySelector("a[href]")) : null;
        return {
          titleHref: titleLink ? titleLink.getAttribute("href") : null,
          titlePresent: titleLink ? titleLink.getAttribute("data-shell") : null,
          // A value on the header element itself wins; else the
          // marked element's words.
          title: h.getAttribute("data-shell-title") || (name ? (name.textContent || "").replace(/\\s+/g, " ").trim() : null) || null,
          subtitle: sub ? ((sub.textContent || "").replace(/\\s+/g, " ").trim() || null) : null,
          drawsTitle: h.hasAttribute("data-shell-title-drawn") ? true : null,
          items: items
        };
      }

      // The title's menu ([data-shell-menu]): a nav of ordinary links,
      // grouped by any [role="group"] with an aria-label, the present one
      // aria-current. The bar's title opens it as a native menu, so it
      // is in memory before anyone taps.
      function linkWords(a) {
        var c = a.cloneNode(true);
        Array.prototype.forEach.call(c.querySelectorAll("[data-shell-subtitle]"), function(x) { x.remove(); });
        var t = c.querySelector("[data-shell-title]");
        return ((t || c).textContent || "").replace(/\\s+/g, " ").trim();
      }
      // Links that ask for their destination to be kept ready
      // (data-shell-warm on a popover or sheet link): the shell makes
      // that screen ahead of time, loaded and connected.
      function readWarm() {
        var out = [];
        Array.prototype.forEach.call(document.querySelectorAll("a[data-shell-warm][href]"), function(a) {
          var present = a.getAttribute("data-shell");
          if ((present === "popover" || present === "sheet") && a.href) {
            out.push({ href: a.href, present: present });
          }
        });
        return out;
      }

      // The page's own <meta name="theme-color"> tags, each with its
      // media, normalised: the app remembers them to paint its window
      // before the next launch's first page.
      function readThemeColors() {
        var out = [];
        Array.prototype.forEach.call(document.querySelectorAll('meta[name="theme-color"]'), function(m) {
          var c = normalizeColor(m.getAttribute("content") || "");
          if (c) { out.push({ media: m.getAttribute("media"), color: c }); }
        });
        return out;
      }

      function readMenu() {
        var nav = document.querySelector("[data-shell-menu]");
        if (!nav) { return []; }
        var groups = [], byEl = [];
        Array.prototype.forEach.call(nav.querySelectorAll("a[href]"), function(a) {
          var g = a.closest('[role="group"]');
          if (g && !nav.contains(g)) { g = null; }
          var i = byEl.indexOf(g);
          if (i === -1) {
            byEl.push(g);
            groups.push({ label: g ? g.getAttribute("aria-label") : null, items: [] });
            i = groups.length - 1;
          }
          var sub = a.querySelector("[data-shell-subtitle]");
          var current = a.getAttribute("aria-current");
          groups[i].items.push({
            label: a.getAttribute("data-shell-label") || linkWords(a),
            detail: sub ? ((sub.textContent || "").replace(/\\s+/g, " ").trim() || null) : null,
            icon: a.getAttribute("data-shell-icon"),
            href: a.getAttribute("href"),
            current: !!current && current !== "false"
          });
        });
        return groups;
      }

      // The page's own heading is the large title:
      // while it is on screen the bar's title is blank, and as it scrolls
      // away the bar says it, as the platform's large titles collapse. A
      // page may name its heading (data-shell-heading); else its first h1.
      var headingObserver = null;
      function watchHeading() {
        if (headingObserver) { headingObserver.disconnect(); headingObserver = null; }
        // The page's named heading, else its first h1 that is drawn (the
        // phone header's h1 is hidden under the mark and must not count).
        var h = document.querySelector("[data-shell-heading]");
        if (!h) {
          var all = document.querySelectorAll("h1");
          for (var i = 0; i < all.length; i++) {
            // Drawn at a readable size: a heading kept for screen readers
            // only is clipped to a pixel and must not count (the hub's).
            var r = all[i].getBoundingClientRect();
            if (r.width > 8 && r.height > 8) { h = all[i]; break; }
          }
        }
        if (!h || !window.IntersectionObserver) { post({ kind: "heading", visible: false }); return; }
        // Its state NOW, before the observer's first callback (which comes
        // a frame or more later): the bar holds its title until the page
        // has said whether the heading is on screen, so the title never
        // shows for a frame and then hides under it.
        var box = h.getBoundingClientRect();
        var onScreen = box.bottom > 0 && box.top < (window.innerHeight || document.documentElement.clientHeight);
        post({ kind: "heading", visible: onScreen, text: (h.textContent || "").trim() });
        headingObserver = new IntersectionObserver(function(entries) {
          post({ kind: "heading", visible: entries[entries.length - 1].isIntersecting, text: (h.textContent || "").trim() });
        }, { threshold: 0 });
        headingObserver.observe(h);
      }

      // The place's mark, for the bar: whatever the header draws beside
      // its name ([data-shell-mark]), as a small picture. A logo or an
      // avatar is drawn to a canvas; a lettered badge is sent as its
      // letter and colours, since a styled box is not a picture.
      var lastMark = null;
      function postMark(payload) {
        var key = JSON.stringify(payload);
        if (key === lastMark) { return; }
        lastMark = key;
        post(payload);
      }
      function readMark() {
        var h = document.querySelector('[data-shell-chrome="header"]');
        var m = h && h.querySelector("[data-shell-mark]");
        if (!m) { postMark({ kind: "mark" }); return; }
        var pic = m.querySelector("img, svg");
        if (pic) {
          var size = 64;
          var canvas = document.createElement("canvas");
          canvas.width = size; canvas.height = size;
          var ctx = canvas.getContext("2d");
          var done = function(img) {
            try {
              ctx.drawImage(img, 0, 0, size, size);
              postMark({ kind: "mark", image: canvas.toDataURL("image/png") });
            } catch (e) {
              if (pic.tagName === "IMG") { postMark({ kind: "mark", src: pic.currentSrc || pic.src }); }
            }
          };
          if (pic.tagName === "IMG") {
            if (pic.complete && pic.naturalWidth > 0) { done(pic); }
            else { pic.addEventListener("load", function() { done(pic); }, { once: true }); }
          } else {
            var svg = pic.cloneNode(true);
            svg.setAttribute("xmlns", "http://www.w3.org/2000/svg");
            if (!svg.getAttribute("width")) { svg.setAttribute("width", size); svg.setAttribute("height", size); }
            // currentColor resolves against the page; bake the colour in.
            svg.style.color = getComputedStyle(pic).color;
            var url = URL.createObjectURL(new Blob([new XMLSerializer().serializeToString(svg)], { type: "image/svg+xml" }));
            var img = new Image();
            img.onload = function() { done(img); URL.revokeObjectURL(url); };
            img.onerror = function() { URL.revokeObjectURL(url); };
            img.src = url;
          }
          return;
        }
        var text = (m.textContent || "").trim();
        var box = m.querySelector("*") || m;
        var cs = getComputedStyle(box);
        // Colours as the page computes them may be oklch(); a canvas
        // normalises any CSS colour to #rrggbb or rgba().
        var norm = function(c) {
          try {
            var cv = document.createElement("canvas"); cv.width = 1; cv.height = 1;
            var x = cv.getContext("2d"); x.fillStyle = c; x.fillRect(0, 0, 1, 1);
            var d = x.getImageData(0, 0, 1, 1).data;
            return "rgba(" + d[0] + ", " + d[1] + ", " + d[2] + ", " + (d[3] / 255) + ")";
          } catch (e) { return c; }
        };
        postMark({ kind: "mark", text: text.slice(0, 2), bg: norm(cs.backgroundColor), fg: norm(cs.color) });
      }

      // The page's own height: its body's, with the body's margins, for a
      // popover or a sheet sized to its content.
      var reportedHeight = null;
      function pageHeight() {
        var b = document.body;
        if (!b) { return null; }
        var cs = window.getComputedStyle(b);
        return Math.ceil(b.scrollHeight + (parseFloat(cs.marginTop) || 0) + (parseFloat(cs.marginBottom) || 0));
      }

      // The page's columns that are pages of their own: data-shell-pane on
      // the sidebar or the inspector names the page that column is.
      function readPanes() {
        var out = {};
        [["sidebar", "[data-shell-sidebar][data-shell-pane]"],
         ["inspector", "[data-shell-inspector][data-shell-pane]"]].forEach(function(pair) {
          var el = document.querySelector(pair[1]);
          if (!el) { return; }
          // No address of its own: the column is this same page's (shown
          // alone in the pane), at the cost of drawing the page twice.
          try { out[pair[0]] = new URL(el.getAttribute("data-shell-pane") || location.href, location.href).href; } catch (e) {}
        });
        return out;
      }

      function state(nav) {
        measureSidebar();
        watchHeading();
        readMark();
        post({
          kind: "state",
          url: window.location.href,
          values: readValues(),
          tabs: readTabs(),
          // The screen hides the bar while it is on top (a chat, whose
          // composer is the bottom of a phone): its tabs still say the
          // sections, for a wide window and for the screens beneath.
          tabsHidden: readTabsHidden(),
          header: readHeader(),
          menu: readMenu(),
          warm: readWarm(),
          themeColors: readThemeColors(),
          height: (reportedHeight = pageHeight()),
          panes: readPanes(),
          nav: nav || null
        });
      }

      // Which way the page is scrolling, for a bar that folds while a
      // person reads and unfolds when they come back up: one message per
      // change of direction past a small threshold, never per pixel.
      // The page's top edge: at it, the bar stands with no divider, as a
      // Mac window's title bar does; scrolled under, the divider shows.
      // "The page" is the document, or a part of it that scrolls in its
      // place: an app-like page keeps a fixed frame and scrolls one column
      // inside it, and the document itself never moves. A part counts when
      // it is at least half the window tall, so a box of code or a list
      // scrolled inside the page folds nothing.
      var scroller = null;
      var atTop = window.scrollY < 4;
      var lastY = window.scrollY, scrollDown = null;
      document.addEventListener("scroll", function(event) {
        var target = event.target;
        var part = (target === document || target === document.documentElement || target === document.body) ? null : target;
        if (part && (part.nodeType !== 1 || part.clientHeight < window.innerHeight / 2)) { return; }
        var y = part ? part.scrollTop : window.scrollY;
        if (part !== scroller) { scroller = part; lastY = y; }
        var dy = y - lastY;
        var top = y < 4;
        if (top !== atTop) { atTop = top; post({ kind: "edge", top: top }); }
        if (Math.abs(dy) < 24) { return; }
        lastY = y;
        var down = dy > 0 && y > 80;
        if (down !== scrollDown) { scrollDown = down; post({ kind: "scroll", down: down }); }
      }, { passive: true, capture: true });

      // Finger-down head start: a push destination begins loading before
      // the click completes (~100-300ms of free overlap with the tap).
      // Scroll-touches over links fire this too — harmless: one pending
      // prewarm at a time, replaced on the next.
      window.addEventListener("pointerdown", function(e) {
        var a = e.target && e.target.closest && e.target.closest('a[data-shell="push"]');
        if (!a || !a.href) { return; }
        post({ kind: "prewarm", href: a.href });
      }, true);

      // Press and hold: a link that says how it opens (push, sheet,
      // popover) may be held for the platform's preview of where it goes.
      // The shell is told which link is under the finger and how it would
      // open; every other link is not held at all (no callout), as before.
      var held = 'a[data-shell="push"], a[data-shell="sheet"], a[data-shell="popover"], a[data-shell="window"]';
      var callout = document.createElement("style");
      callout.textContent = "a { -webkit-touch-callout: none; } " + held + " { -webkit-touch-callout: default; }";
      (document.head || document.documentElement).appendChild(callout);
      window.addEventListener("pointerdown", function(e) {
        var a = e.target && e.target.closest && e.target.closest(held);
        if (!a || !a.href) { return; }
        post({
          kind: "press",
          href: a.href,
          present: a.getAttribute("data-shell"),
          under: a.getAttribute("data-shell-under") || null,
          // A file the link stands for (a picture, a document), offered
          // to the system's share sheet from the held link's menu.
          share: a.getAttribute("data-shell-share") || null
        });
      }, true);

      // Link interception (interfaces doc §5, `navigate`): CAPTURE phase, so
      // this runs strictly before LiveView's bubble-phase click handlers.
      // Only anchors that explicitly declare a non-inline presentation are
      // touched — everything else stays LiveView's (or the browser's).
      // A link to a page BENEATH this one opens as a new screen, pushed,
      // unless it says otherwise: a row to its record, a record to its
      // settings page. The platform's own habit, and the way back is the
      // native ‹ and the swipe (WebKit's history swipe is off, so an
      // inline step had no way back: back skipped the page you had just come from).
      // Beneath means a same-origin path with more
      // segments than this page's. A link up or sideways (Cancel, an
      // eyebrow, a sibling section) stays inline; so does a replace, a
      // patch, a form, and anything the chrome or the bar owns.
      function deeper(a) {
        if (!a.href || a.hasAttribute("data-shell") || a.hasAttribute("data-method")) { return false; }
        // A file to save, or a link that names another window, is not a screen.
        if (a.hasAttribute("download") || a.hasAttribute("target")) { return false; }
        if (a.closest("[data-shell-chrome], [data-shell-tabs], [data-shell-item]")) { return false; }
        if (a.getAttribute("data-phx-link") === "patch") { return false; }
        if (a.getAttribute("data-phx-link-state") === "replace") { return false; }
        var url;
        try { url = new URL(a.href, location.href); } catch (err) { return false; }
        if (url.origin !== location.origin || url.hash) { return false; }
        // Beneath this page or beneath its parent (a list filtered by its
        // last segment, /connections/ais, still lists /connections/12).
        var here = location.pathname.split("/").filter(Boolean);
        var there = url.pathname.split("/").filter(Boolean);
        if (there.length <= here.length) { return false; }
        var base = here.slice(0, Math.max(here.length - 1, 1));
        for (var i = 0; i < base.length; i++) { if (base[i] !== there[i]) { return false; } }
        return true;
      }

      // A wide window (a Mac, an iPad at full width) shows a page's whole
      // layout, so a push, and the ‹ it brings, is for going DEEPER than
      // the selected sidebar item. Two links stay in
      // place there however they are declared: one to a sidebar row
      // (selecting the item), and a patch (the page shows the destination
      // itself: another chat beside the same list, which a new screen
      // blanked and redrew: "this kind of gross flicker"). The breakpoint
      // is the page's own, the one that marks `shell-native`. The sidebar
      // is the element that says `data-shell-sidebar`, or (GBrain's, kept
      // forever) the one with id `facet-rail`.
      var compact = window.__lvShellAlwaysWide === true
        ? { matches: false }
        : window.matchMedia("(max-width: 767px)");
      function inPlaceOnWide(a) {
        if (compact.matches) { return false; }
        if (a.getAttribute("data-phx-link") === "patch") { return true; }
        var url;
        try { url = new URL(a.href, location.href); } catch (err) { return false; }
        var rows = document.querySelectorAll("[data-shell-sidebar] a[href], #facet-rail a[href]");
        for (var i = 0; i < rows.length; i++) {
          var row;
          try { row = new URL(rows[i].href, location.href); } catch (err) { continue; }
          if (row.pathname === url.pathname) { return true; }
        }
        return false;
      }

      // Set while the bar's title clicks its link, so a popover it opens
      // can stand under the title.
      var fromTitle = false;

      // A press on something marked data-shell-feedback is felt: the
      // system's tap, light unless it says "medium" or "heavy".
      window.addEventListener("click", function(e) {
        var f = e.target && e.target.closest && e.target.closest("[data-shell-feedback]");
        if (!f || f.disabled) { return; }
        post({ kind: "feedback", style: f.getAttribute("data-shell-feedback") || "light" });
      }, true);

      // A web popover that has a page of its own: the button that opens it
      // (popovertarget) names that page (data-shell-href) and how the app
      // shows it (data-shell: popover or sheet). The app opens the page its
      // own way; the web's popover, which a browser shows, stays shut.
      window.addEventListener("click", function(e) {
        var b = e.target && e.target.closest && e.target.closest("[popovertarget][data-shell][data-shell-href]");
        if (!b || b.disabled) { return; }
        var how = b.getAttribute("data-shell");
        if (how !== "popover" && how !== "sheet") { return; }
        e.preventDefault();
        e.stopPropagation();
        post({
          kind: "navigate",
          href: new URL(b.getAttribute("data-shell-href"), location.href).href,
          present: how,
          under: null,
          anchor: null
        });
      }, true);

      window.addEventListener("click", function(e) {
        var a = e.target && e.target.closest && e.target.closest("a[href]");
        if (!a) { return; }
        if (e.metaKey || e.ctrlKey || e.shiftKey || e.altKey || e.button !== 0) { return; }
        var present = a.getAttribute("data-shell") || (deeper(a) ? "push" : null);
        if (present === "push" && inPlaceOnWide(a)) { present = null; }
        // Files to look at (a picture, a PDF): the system's own viewer
        // shows them, every such link in the page in the row, opened at
        // the one pressed. The file is the link's data-shell-share, else
        // where it leads.
        if (present === "preview") {
          e.preventDefault();
          e.stopPropagation();
          var files = [], frames = [], seen = {}, at = 0;
          Array.prototype.forEach.call(document.querySelectorAll('a[data-shell="preview"]'), function(l) {
            var file;
            try { file = new URL(l.getAttribute("data-shell-share") || l.href, location.href).href; } catch (err) { return; }
            if (seen[file] == null) {
              seen[file] = files.length;
              files.push(file);
              // Where it stands in the page (its picture, if it holds one):
              // the viewer opens out of there and closes back into it.
              var box = (l.querySelector("img") || l).getBoundingClientRect();
              frames.push([box.left, box.top, box.width, box.height]);
            }
            if (l === a) { at = seen[file]; }
          });
          post({ kind: "preview", files: files, frames: frames, at: at });
          return;
        }
        if (["push", "sheet", "popover", "window", "dismiss", "external"].indexOf(present) === -1) { return; }
        e.preventDefault();
        e.stopPropagation();
        // data-shell-under: a deep-link push declares the screen
        // that belongs BENEATH it (e.g. hub thread rows name the workspace's
        // threads list) so back means "up", not "where I came from".
        post({
          kind: "navigate",
          href: a.href || null,
          present: present,
          under: a.getAttribute("data-shell-under") || null,
          anchor: fromTitle ? "title" : null
        });
      }, true);

      // The page's own loading lifecycle (LiveView's page-loading events:
      // a live navigation, a form submit, a reconnect) reaches the shell,
      // which draws the platform's indicator in the bar; the web's own
      // bar stays out of the app. The shell adds the
      // document loads it sees itself, so one indicator covers the
      // latency the page cannot see (before its first byte) and the
      // latency the shell cannot (a round trip on the socket).
      // LiveView says why: "error" is a dropped socket on its way back,
      // which the page's own pill words; the shell's bar says nothing of it.
      window.addEventListener("phx:page-loading-start", function(e) {
        post({ kind: "loading", on: true, reason: (e.detail && e.detail.kind) || null });
      });
      window.addEventListener("phx:page-loading-stop", function() {
        post({ kind: "loading", on: false });
      });

      // Server-driven native acts (interfaces doc §5, `action`): LiveView's
      // push_event("shell-action", {name}) surfaces as this window event.
      window.addEventListener("phx:shell-action", function(e) {
        post({ kind: "action", name: (e.detail && e.detail.name) || null });
      });

      // Down-calls (interfaces doc §5): activate clicks the real anchor —
      // LiveView handles the navigation; native never routes.
      window.__lvShellActivate = function(id) {
        var a = document.querySelector('[data-shell-tabs] [data-shell-tab="' + id + '"]');
        if (a) { a.click(); }
      };

      // A nav-bar item tap clicks the header's own control: the server
      // decided where ‹, ≡ and the rest go, and a control that declares a
      // presentation (the chat's settings sheet) resolves through the
      // capture listener above exactly as a finger would.
      window.__lvShellItem = function(id) {
        var h = document.querySelector('[data-shell-chrome="header"]');
        var a = (h && h.querySelector('[data-shell-item="' + id + '"]')) || document.querySelector('[data-shell-item="' + id + '"]');
        if (a) { a.click(); }
      };

      // The bar's title tapped: click the title's own link.
      window.__lvShellTitle = function() {
        var h = document.querySelector('[data-shell-chrome="header"]');
        var t = h && ownMark(h, "[data-shell-title]");
        var a = t && (t.closest("a[href]") || t.querySelector("a[href]"));
        if (a) {
          fromTitle = true;
          try { a.click(); } finally { fromTitle = false; }
        }
      };

      // An item chosen from the title's menu: click the menu's own link
      // with that href, which resolves as a finger's click would.
      window.__lvShellMenu = function(href) {
        var nav = document.querySelector("[data-shell-menu]");
        var links = nav ? nav.querySelectorAll("a[href]") : [];
        for (var i = 0; i < links.length; i++) {
          if (links[i].getAttribute("href") === href) { links[i].click(); return; }
        }
      };

      // Go to a page in place, as a live link does: the main pane when a
      // row in the sidebar beside it is picked. LiveView takes the click
      // (a live navigation, the same connection); a page without it loads.
      window.__lvShellGo = function(href) {
        var a = document.createElement("a");
        a.href = href;
        a.setAttribute("data-phx-link", "redirect");
        a.setAttribute("data-phx-link-state", "push");
        a.setAttribute("data-shell", "inline");
        a.hidden = true;
        (document.querySelector("[data-phx-main]") || document.body).appendChild(a);
        a.click();
        a.remove();
      };

      // Handshake ack: only called by native AFTER its chrome is rendered.
      window.__lvShellAck = function(mode) {
        // A phone-shaped window only: a wide one keeps the web's chrome
        // (ShellScreen.markScript has the rule). The drawer is a phone's.
        var compact = window.__lvShellAlwaysWide !== true &&
          (!window.matchMedia || window.matchMedia("(max-width: 767px)").matches);
        if (!window.__lvShellPageWide || compact) { document.documentElement.classList.add("shell-toolbar"); }
        if (mode === "drawer" || compact) { document.documentElement.classList.add("shell-native"); }
        // The screen to the left of a section's root has no native bar
        // over it, so its page keeps its own header.
        if (mode === "drawer") { document.documentElement.classList.add("shell-drawer"); }
        // A column of a wide window's split (the sidebar, the inspector):
        // the window's toolbar is over it and the split draws its edges.
        if (mode === "sidebar" || mode === "inspector") {
          var html = document.documentElement;
          html.classList.remove("shell-native", "shell-toolbar");
          html.classList.add("shell-pane", "shell-pane-" + mode);
          // The same page as the main pane's, in a pane (data-shell-pane
          // with no address of its own): only its own column shows, filling
          // the pane. A page made for the pane has no such column, and is
          // left as it is.
          if (!document.getElementById("shell-pane-style")) {
            var col = mode === "sidebar" ? "[data-shell-sidebar]" : "[data-shell-inspector]";
            var css = document.createElement("style");
            css.id = "shell-pane-style";
            css.textContent =
              "html.shell-pane:has(" + col + ") body * { visibility: hidden; }" +
              "html.shell-pane " + col + ", html.shell-pane " + col + " * { visibility: visible; }" +
              "html.shell-pane " + col + " { position: fixed !important; inset: 0 !important; width: auto !important;" +
              " display: flex !important; overflow: auto; z-index: 2147483647; }";
            document.head.appendChild(css);
          }
        }
      };

      window.addEventListener("phx:navigate", function(e) {
        // A live redirect is a new document in all but <head>: the
        // shell:present and shell:sheet metas there spoke for the page as
        // served, so they go, and the new page speaks through its own
        // markup ([data-shell-present], [data-shell-sheet]). A patch stays
        // in its page and keeps them.
        if (e.detail && !e.detail.patch) {
          ['meta[name="shell:present"]', 'meta[name="shell:sheet"]'].forEach(function(sel) {
            var m = document.querySelector(sel);
            if (m) { m.remove(); }
          });
        }
        // phx:navigate can fire before the DOM patch lands (popstate) —
        // settle a beat before reading declarations (interfaces doc §2).
        requestAnimationFrame(function() { setTimeout(function() { state(e.detail); }, 50); });
      });

      // Appearance changes re-derive media-qualified AND computed values —
      // settle a frame first so getComputedStyle sees the re-resolved CSS,
      // then the native frame repaints from the fresh snapshot.
      try {
        window.matchMedia("(prefers-color-scheme: dark)")
          .addEventListener("change", function() {
            requestAnimationFrame(function() { setTimeout(function() { state(null); }, 50); });
          });
      } catch (e) {}

      // The page's sidebar, measured: where its far edge stands, 0 when it
      // is not shown. A window whose toolbar lies over the page starts its
      // title there. Told again as it changes size, so a sidebar that
      // slides open carries the title with it.
      var rail = null, railEdge = -1, railWatch = null;
      function tellSidebar() {
        var box = rail ? rail.getBoundingClientRect() : null;
        var edge = box && box.width > 0 ? Math.round(box.right) : 0;
        if (edge !== railEdge) { railEdge = edge; post({ kind: "sidebar", edge: edge }); }
      }
      function measureSidebar() {
        var el = document.querySelector("[data-shell-sidebar]");
        if (el !== rail) {
          if (railWatch) { railWatch.disconnect(); railWatch = null; }
          rail = el;
          if (el && window.ResizeObserver) { railWatch = new ResizeObserver(tellSidebar); railWatch.observe(el); }
        }
        tellSidebar();
        measureInspector();
      }

      // The page's trailing column (an inspector, a detail column), the
      // same way: where its near edge stands, 0 when it is not shown. A
      // window whose toolbar lies over the page centres its title between
      // the two columns, over what is in the middle.
      var side = null, sideEdge = -1, sideWatch = null;
      function tellInspector() {
        var box = side ? side.getBoundingClientRect() : null;
        var edge = box && box.width > 0 ? Math.round(box.left) : 0;
        if (edge !== sideEdge) { sideEdge = edge; post({ kind: "inspector", edge: edge }); }
      }
      function measureInspector() {
        var el = document.querySelector("[data-shell-inspector]");
        if (el !== side) {
          if (sideWatch) { sideWatch.disconnect(); sideWatch = null; }
          side = el;
          if (el && window.ResizeObserver) { sideWatch = new ResizeObserver(tellInspector); sideWatch.observe(el); }
        }
        tellInspector();
      }

      var moT = null;
      var mo = new MutationObserver(function() {
        clearTimeout(moT);
        moT = setTimeout(function() { state(null); }, 150);
      });

      function start() {
        mo.observe(document.documentElement, {
          subtree: true, childList: true,
          attributes: true, attributeFilter: ["aria-selected", "aria-current", "data-shell-tab", "data-shell-tabs", "data-shell-pane"]
        });
        // A page that grows or shrinks with no node added (a row shown, a
        // picture loaded) says its new height, so a sheet that fits it
        // follows.
        if (window.ResizeObserver && document.body) {
          new ResizeObserver(function() {
            if (pageHeight() === reportedHeight) { return; }
            clearTimeout(moT);
            moT = setTimeout(function() { state(null); }, 50);
          }).observe(document.body);
        }
        state(null);
      }

      if (document.readyState === "loading") {
        document.addEventListener("DOMContentLoaded", start);
      } else {
        start();
      }
    })();
    """
}

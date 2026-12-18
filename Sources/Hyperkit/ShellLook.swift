import Foundation

/// The page's half of a look (`ShellPreview`), spliced into the bridge
/// (`ShellBridge`), where `post` is the shell's handler. Nothing is declared
/// by the page: what it already is says what opens.
///
/// - A picture: an `<img>` that is not inside a link or a button, and is not
///   decorative (`alt=""`, `role="presentation"` or `role="none"`), opens in
///   the app's viewer when tapped, every such picture of the page in the
///   row. The viewer starts on the picture's own loaded bytes, read back
///   from WebKit's cache (`fetch(currentSrc, {cache: "force-cache"})`); its
///   file is the largest candidate of its `srcset`, else its `src`.
/// - A file: a link of the page's own origin whose response is a picture or
///   a PDF opens in the viewer too. Its type is learnt as the finger comes
///   down (a `HEAD`, or the first byte of a `GET` where `HEAD` is refused),
///   so it is usually known when the finger lifts; a click that comes first
///   waits for it, never more than `wait` ms, and then goes on as a link.
///
/// A browser has no bridge: a picture is a picture and a link a link.
enum ShellLook {
    /// How long a link's click waits for its type before it goes on.
    static let wait = 300

    #if os(macOS)
    static let local = """
      window.shellPreview = function(file) {
        if (!(file instanceof File)) { return false; }
        var address = URL.createObjectURL(file);
        try {
          window.webkit.messageHandlers.shell.postMessage({
            kind: "preview", local: address, name: file.name, size: file.size
          });
          return true;
        } catch (_) {
          URL.revokeObjectURL(address);
          return false;
        }
      };
    """
    #else
    static let local = ""
    #endif

    static let script = local + """
      // Looking at pictures and files (protocol: "Pictures and files").
      var lookWait = \(wait);
      var lookTypes = {};
      function lookDecorative(img) {
        var role = (img.getAttribute("role") || "").toLowerCase();
        return img.getAttribute("alt") === "" || role === "presentation" || role === "none";
      }
      function lookable(img) {
        return !!(img && img.tagName === "IMG" && (img.currentSrc || img.getAttribute("src"))
          && !lookDecorative(img) && !img.closest("a[href], button"));
      }
      // The largest picture the page offers: the widest (w) or densest (x)
      // candidate of srcset, else src.
      function lookLargest(img) {
        var best = null, score = -1;
        (img.getAttribute("srcset") || "").split(",").forEach(function(part) {
          var bits = part.trim().split(/\\s+/);
          if (!bits[0]) { return; }
          var d = bits[1] || "1x", n = parseFloat(d);
          if (isNaN(n)) { return; }
          if (n > score) { score = n; best = bits[0]; }
        });
        var src = best || img.getAttribute("src") || img.currentSrc;
        try { return new URL(src, document.baseURI).href; } catch (e) { return null; }
      }
      function lookRow() {
        return Array.prototype.filter.call(document.images, lookable);
      }
      function lookViewable(type) {
        type = (type || "").split(";")[0].trim().toLowerCase();
        return type.indexOf("image/") === 0 || type === "application/pdf";
      }
      // What the page already has of a picture: its bytes, from the cache,
      // or nothing if they do not come at once.
      function lookBytes(img) {
        var src = img.currentSrc || img.src;
        if (!src || !img.complete || !window.fetch) { return Promise.resolve(null); }
        var stop = window.AbortController ? new AbortController() : null;
        var timer = setTimeout(function() { if (stop) { stop.abort(); } }, 250);
        return fetch(src, { cache: "force-cache", credentials: "same-origin", signal: stop ? stop.signal : undefined })
          .then(function(r) { return r.ok ? r.blob() : null; })
          .then(function(blob) {
            if (!blob || blob.size > 20000000) { return null; }
            return new Promise(function(done) {
              var reader = new FileReader();
              reader.onload = function() {
                var url = String(reader.result || "");
                done({ bytes: url.slice(url.indexOf(",") + 1), type: blob.type || null });
              };
              reader.onerror = function() { done(null); };
              reader.readAsDataURL(blob);
            });
          })
          .catch(function() { return null; })
          .then(function(found) { clearTimeout(timer); return found; });
      }
      // One look made ready at a time: taps while its bytes are read are
      // the same tap (the app opens one look at a time as well).
      var lookBusy = false;
      function lookPicture(img) {
        if (lookBusy) { return; }
        lookBusy = true;
        var files = [], frames = [], seen = {}, at = 0;
        lookRow().forEach(function(each) {
          var file = lookLargest(each);
          if (!file) { return; }
          if (seen[file] == null) {
            seen[file] = files.length;
            files.push(file);
            var box = each.getBoundingClientRect();
            frames.push([box.left, box.top, box.width, box.height]);
          }
          if (each === img) { at = seen[file]; }
        });
        var shown = img.currentSrc || img.src;
        lookBytes(img).then(function(found) {
          lookBusy = false;
          post({ kind: "preview", files: files, frames: frames, at: at, picture: true,
                 shown: shown, bytes: found && found.bytes, type: found && found.type });
        });
      }
      // A link that could stand for a file: of this origin, not a page the
      // app already knows how to open, not a download or another window.
      function lookLink(a) {
        if (!a || !a.href || a.hasAttribute("download") || a.hasAttribute("target")) { return false; }
        var how = a.getAttribute("data-shell");
        if (["push", "sheet", "popover", "window", "dismiss", "external"].indexOf(how) !== -1) { return false; }
        if (a.hasAttribute("data-phx-link")) { return false; }
        var url;
        try { url = new URL(a.href, location.href); } catch (e) { return false; }
        if (url.origin !== location.origin || (url.hash && url.pathname === location.pathname)) { return false; }
        return true;
      }
      // Its type, asked of the server with the page's session.
      function lookType(href) {
        if (lookTypes[href]) { return lookTypes[href]; }
        var type = function(r) { return (r && r.ok && r.headers.get("Content-Type")) || ""; };
        lookTypes[href] = fetch(href, { method: "HEAD", credentials: "same-origin" })
          .then(function(r) {
            if (r.status !== 405 && r.status !== 501) { return type(r); }
            var stop = window.AbortController ? new AbortController() : null;
            return fetch(href, { headers: { Range: "bytes=0-0" }, credentials: "same-origin", signal: stop ? stop.signal : undefined })
              .then(function(g) { var t = type(g); if (stop) { stop.abort(); } return t; });
          })
          .catch(function() { return ""; });
        return lookTypes[href];
      }
      window.addEventListener("pointerdown", function(e) {
        var a = e.target && e.target.closest && e.target.closest("a[href]");
        if (lookLink(a)) { lookType(a.href); }
      }, true);
      function lookFile(a) {
        var box = a.getBoundingClientRect();
        post({ kind: "preview", files: [a.href], frames: [[box.left, box.top, box.width, box.height]], at: 0, picture: false });
      }
      // A link: a file opens in the viewer; anything else goes on as a link,
      // as soon as its type is known, or after lookWait ms.
      window.addEventListener("click", function(e) {
        var a = e.target && e.target.closest && e.target.closest("a[href]");
        if (!a || a.__lvLookPass || !lookLink(a)) { return; }
        if (e.metaKey || e.ctrlKey || e.shiftKey || e.altKey || e.button !== 0) { return; }
        e.preventDefault();
        e.stopImmediatePropagation();
        var gone = false;
        var goOn = function() {
          if (gone) { return; }
          gone = true;
          a.__lvLookPass = true;
          try { a.click(); } finally { a.__lvLookPass = false; }
        };
        setTimeout(goOn, lookWait);
        lookType(a.href).then(function(type) {
          if (gone) { return; }
          if (lookViewable(type)) { gone = true; lookFile(a); } else { goOn(); }
        });
      }, true);
      // A picture: in the bubble phase, so a page that handles the tap
      // itself (and says so with preventDefault) keeps it.
      window.addEventListener("click", function(e) {
        if (e.defaultPrevented || e.button !== 0) { return; }
        var img = e.target && e.target.closest && e.target.closest("img");
        if (!lookable(img)) { return; }
        e.preventDefault();
        lookPicture(img);
      });
    """
}

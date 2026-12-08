# Hyperkit — the two transport interfaces

> **Status:** reference.
> **Ground truth:** `phoenix_live_view` **1.1.31**. Every claim below carries a source
> reference; re-verify them on any LiveView bump.

The shell sits on exactly two interfaces: **LiveView's JS runtime** (navigation that
never touches HTTP) and **WebKit** (navigation that does). This document is the study
of both — what each one actually fires, what each one can and cannot see, and the
narrowest waist we can squeeze them through so everything above it stays simple.

---

## 1. How LiveView actually navigates

There are five distinct navigation kinds, and they behave differently enough that the
shell must not blur them:

| # | kind | trigger | socket | history | document |
|---|---|---|---|---|---|
| 1 | **patch** | `<a data-phx-link="patch">` / `push_patch` | same LiveView, `handle_params` only | `pushState` (`live_socket.js:1069`) | untouched |
| 2 | **live redirect** | `<a data-phx-link="redirect">` / `push_navigate` | same socket, LiveView remounts (`replaceMain`) | `pushState` (`live_socket.js:1116`) | untouched |
| 3 | **document redirect** | plain `<a>`, `redirect(external:)`, or any live nav while the socket is down | `unload()` → clean disconnect (`live_socket.js:247`) | browser-native | full load |
| 4 | **popstate** | back/forward through 1 or 2 | replays the stored kind: patch → `pushLinkPatch`, redirect → `replaceMain` (`live_socket.js:963-971`) | browser-native | untouched |
| 5 | **form submit** (non-phx) | plain `<form>` | `unload()` | browser-native | full load |

Facts with load-bearing consequences:

- **LiveView owns `pushState` completely.** It stamps every entry with
  `{type: "patch"|"redirect", id, scroll, position}` and tracks its own position
  counter in `sessionStorage` to derive back-vs-forward direction on popstate
  (`live_socket.js:936-949`). The shell must never call `pushState` itself.
- **Links carry their transport in the DOM.** `data-phx-link="patch|redirect"`
  (`constants.js:19`) marks a socket navigation; its absence means a document load.
  **The bridge can classify any anchor before it is clicked** — no guessing, no
  waiting to see what happens.
- **Degradation to document loads is built in.** `pushHistoryPatch` and
  `historyRedirect` both bail to `Browser.redirect(href)` — a full document load —
  when the socket is down (`live_socket.js:1041-1043, 1090-1092`). A suspended
  screen that somehow navigates stays *correct*, just slower. The shell's
  suspend-covered-screens strategy leans on this.
- **Plain-anchor clicks disconnect cleanly first.** `isNewPageClick` (`dom.js:119`)
  → `unload()` → socket closes *before* the document load starts. WebKit then sees a
  perfectly ordinary navigation. Note `e.defaultPrevented` short-circuits this check —
  a bridge `preventDefault()` fully cancels the navigation, LiveView included.
- **LiveView's click listeners are bubble-phase on `window`**
  (`live_socket.js:975`). A capture-phase listener runs strictly before them: the
  bridge can observe or veto any activation without patching LiveView.

## 2. What LiveView's runtime emits (the observable surface)

| event | payload | fires on | source |
|---|---|---|---|
| `phx:navigate` (window) | `{href, patch: bool, pop: bool, direction: "forward"\|"backward"}` | **every** socket navigation: patch, live redirect, and popstate | `live_socket.js:950, 1078, 1126` |
| `phx:page-loading-start/stop` (window) | `{to, kind}` — kinds `"initial"`, `"patch"`, `"redirect"`, `"error"`, `"element"` | join, live navs, view crash | `view.js:1161, 1282; live_socket.js:1034` |
| `phx:<event>` (window) | whatever the server sent | every server `push_event` with no hook target | `live_socket.js:1025-1031` |

Two traps the study caught:

1. **`phx:page-loading-*` misses popstate.** The popstate handler calls
   `pushLinkPatch`/`replaceMain` directly, *not* wrapped in `withPageLoading`
   (`live_socket.js:958-971`). A shell keyed on page-loading events silently ignores
   every back/forward navigation. **`phx:navigate` is the authoritative navigation
   signal**; page-loading events are only a progress indicator.
2. **`phx:navigate` timing varies.** On patch it fires after the DOM is updated; on
   popstate it fires *before* `requestDOMUpdate` runs. Declarations must therefore be
   re-read on a settle (microtask + rAF) after the event — or, more robustly, from a
   debounced `MutationObserver` watching `data-shell-*`/`meta[name^="shell:"]`, with
   `phx:navigate` supplying only the URL and direction.

The `kind: "error"` page-loading-start (`view.js:1282`, `displayError`) is the one
place LiveView announces "this view is sick" (server crash, join failure) — the shell's
signal that a screen is degraded, without scraping any DOM.

The `phx:<event>` dispatch is what makes the imperative channel real: a server-side
`Hyperkit.dismiss(socket)` is just `push_event(socket, "shell:dismiss", %{})`,
which the bridge hears as the window event `phx:shell:dismiss`. In a plain browser
nothing listens, and it is silently — correctly — nothing.

## 3. What WebKit sees (and cannot see)

| callback | tells the shell | shell's use |
|---|---|---|
| `decidePolicyFor navigationAction` | URL, `navigationType` (.linkActivated, .formSubmitted, .backForward, .other), target frame | veto point: cross-origin → system browser; staged non-inline presentations → cancel here, open a screen instead |
| `decidePolicyFor navigationResponse` | **status code + response headers** | `X-Shell-Present`, `401`/`403`, `Content-Disposition: attachment` → `.download` |
| `didStartProvisionalNavigation` / `didFinish` | document load progress | loading UI; declarations re-read on finish |
| `didFailProvisionalNavigation` | DNS/offline/TLS failures | the retry path (cold start) or in-place error |
| `webContentProcessDidTerminate` | renderer died | reload the URL — never a white screen |
| `WKScriptMessageHandler` | bridge messages | the entire content-side interface (§5) |
| KVO on `webView.url` | **fires on `pushState` too** | cross-check that bridge and WebKit agree on the URL — diagnostic, not authoritative |

The blind spot that shapes the whole architecture: **WebKit has no delegate callback
for `pushState`.** Navigation kinds 1, 2, and 4 — most of the app — are invisible to
`WKNavigationDelegate`. The bridge is not a convenience; it is the *only* witness to
LiveView navigation. (The `webView.url` KVO does tick on pushState, but carries no
kind, no direction, and no declarations — useful as a consistency check only.)

Three WebKit facts the shell builds on:

- **`WKUserScript` at `.atDocumentStart` re-injects on every document load.** The
  bridge never needs manual re-installation after kind-3/5 navigations; only its
  handshake state resets, which is exactly right (new document, new handshake).
- **`WKBackForwardList` includes pushState entries.** `goBack()` over a LiveView
  entry emits `popstate`, which LiveView handles as kind 4. Web history and native
  history are one list, and LiveView is already its interpreter.
- **`takeSnapshot(with:)`** renders the current view into a `UIImage`/`NSImage`
  off-thread — the screenshot-cache primitive (§6).

## 4. What constitutes "going from one screen to another"

The question the whole design turns on. The answer, as one decision path evaluated
**at activation time** (capture-phase click, before LiveView or WebKit act):

```
tap/click on <a> (or native tab/menu activation of one)
│
├─ cross-origin? ──────────────────────────► system browser. Never a screen.
│
├─ data-shell ∈ {push, sheet, popover}? ───► preventDefault. Native creates a
│                                            Screen(url, presentation); its web
│                                            view loads the URL. THE ONLY WAY
│                                            A SCREEN IS BORN from content.
│
├─ data-shell = dismiss? ──────────────────► preventDefault. Native closes the
│                                            screen. Nothing loads anywhere.
│
└─ otherwise (inline, the default) ────────► don't touch the event.
   │
   ├─ data-phx-link present? ──► LiveView handles it entirely (kinds 1/2/4).
   │                             Same screen, same web view, same socket.
   │                             Bridge reports phx:navigate afterward.
   │
   └─ plain anchor ────────────► LiveView unload()s; WebKit performs a document
                                 load in the SAME web view. Same screen whose
                                 document — and bridge handshake — got replaced.
```

Plus the two arrivals that don't start from a link:

- **A response can promote itself**: `X-Shell-Present: sheet` on a redirect (or a
  `401`/`403` status) reaches `decidePolicyFor navigationResponse` → cancel → present
  a new screen with that URL. This is the only screen-birth WebKit initiates.
- **A patch can never promote itself.** Kinds 1/2/4 stay in their screen by
  construction — there is no response to carry a header and the bridge does not
  preventDefault after the fact. A LiveView destination that wants presentation gets
  it via its `<meta name="shell:present">` **only when arrived at by document load or
  screen creation**. Inline socket navigation *within* a screen never spawns screens.
  (This closes a loop the main design's §3 edge rules state from the other side.)

So: **a screen is born from exactly three events** — a `data-shell` link activation, a
promoting response envelope, or a native intent (tab bar at launch, deep link, push
notification). Everything else is the same screen changing state.

## 5. The narrow waist

Everything above reduces to a deliberately tiny protocol. The design rule that keeps
it tiny:

> **WebKit handles the envelope. The bridge handles the content. Native never parses
> HTML; JS never decides policy.**

**Up (JS → native).** The bridge (`ShellBridge.swift`) posts these, each
`{kind, …}`; native drops any kind or field it does not know:

```
state    {url, values: {title, themeColor, accentColor, present, sheet, probe,
          account, <app keys>...}, tabs, tabsHidden, header: {title,
          subtitle, items: [{id, label, icon, href, toolbar, wideOnly,
          priority}], titleHref, titlePresent} | null, menu, warm,
          themeColors, height, folds, nav}
navigate {href, present: "push" | "sheet" | "popover" | "dismiss" | "external",
          under, anchor: "title" | null, newWindow: true | null}
          — a declared link clicked; newWindow when a modifier was held
prewarm  {href}            — finger-down on a push link
press    {href, present, under, share} — the link under the finger, should it be held
loading  {on, reason}      — the page's own round trip (phx:page-loading-*)
heading  {visible, text}   — the page's large title on or off screen
mark     {image | src | text, bg, fg} — the picture beside the title
sidebar  {edge}            — where the page's sidebar ends
edge     {top}             — the page at its top
scroll   {down}            — which way the page is scrolling
action   {name}            — phx:shell-action; no verb is defined, any name does nothing
```

**Values cross the waist platform-neutral.** The bridge normalizes before
posting: query values marked `kind: "color"` are rasterized through a 1×1
canvas and read back as sRGB bytes — because Color-4 WebKit serializes
computed styles AND canvas fillStyle in their authored space (oklch stayed
oklch through two "normalizers"; caught on camera as a black frame). Native
parses exactly two color shapes, hex and rgb(); everything else is the
bridge's problem. This is "the bridge handles content" extended to its
corollary: **native never parses CSS either.**

`state` is a **full snapshot, not a delta** — sent on handshake, on `phx:navigate`
(post-settle), and on debounced `data-shell` mutations. Native diffs successive
snapshots and animates the differences. Snapshots make the bridge nearly stateless and
absorb every DOM-timing subtlety in §2; deltas would re-import them all.
`themeColor` mirrors `meta[name="theme-color"]` — native paints its container with it,
exactly the way Safari tints its chrome from the same meta, so the web page and the
native frame read as one surface.
`action` relays `phx:shell-action`; no action is defined, so it does nothing.

`navigate` is §4's first arrow made concrete: a **capture-phase** click listener (runs
strictly before LiveView's bubble-phase handlers, §1) sees an anchor whose `data-shell`
names a non-inline presentation, calls `preventDefault()` + `stopPropagation()`, and
hands the intent to native. The href still came from server HTML — native receives a
destination, it never composes one, so "the client never routes" survives interception.
Anchors without `data-shell` are never touched: inline stays LiveView's, at full speed,
and in a plain browser the attribute is inert and the link works as it always did.

**Down (native → JS).** Native calls functions the bridge installs, or sets
what CSS reads on `<html>`:

```
window.__lvShellActivate(tabID)   // click a tab's link
window.__lvShellItem(itemID)      // click a header item (a toolbar button tapped)
window.__lvShellTitle()           // click the title's link
window.__lvShellMenu(href)        // click a title menu's link
window.__lvShellAck(mode?)        // the handshake: shell-toolbar, shell-native, shell-drawer
liveSocket.disconnect() / connect()             // suspend and resume
--shell-inset-bottom, --shell-inset-top          // chrome geometry, CSS custom properties
data-shell-drawn="<roles>"                       // what the app drew for this page (ShellChrome)
```

Every native control acts on content by clicking the page's own element:
native never routes. `data-shell-drawn` is the one fact about the chrome the
page is told in words; it is set once the page has reported, and again
whenever the chrome's plan for that screen changes.

**Native-internal, the normalized event a screen emits** (`ShellScreenEvent`):

```swift
enum ShellScreenEvent {
  case state(ShellState)                  // bridge `state` snapshot
  case navigate(URL?, ShellPresentation, URL?) // a declared link, with its `under`
  case prewarm(URL)                       // finger-down on a push link
  case scroll(down: Bool)                 // the bar folds and unfolds
  case action(String, [String: String])   // no verbs are defined
}
```

A response that asks for a presentation (`X-Shell-Present`), a load failure
and a dead web process are handled on the screen itself (`presentFromResponse`,
`loadFailure`, a reload), not as events.

Each side can be faked in tests: the Swift core with no web view at all, the
bridge with a web view and no stack.

### The three dispatchers

Three contexts — **server**, **WebKit page**, **Swift app** — and each pair already
has exactly one channel pair. The discipline is that each context owns ONE dispatcher
that everything routes through; no side channels, no per-feature plumbing:

| edge | → direction | ← direction | dispatcher |
|---|---|---|---|
| server ↔ page | HTML/patches (declarations) + `push_event` (imperatives) | link activations, form posts — ordinary hypermedia | LiveView itself; the shell adds nothing |
| page ↔ app | `state` / `action` messages | `activate` / `configure` | the bridge (JS) and `ShellScreen.receive` (Swift) |
| server ↔ app | response headers (`X-Shell-*`, status, Content-Disposition) | plain HTTPS to server endpoints (session exchange, future server modules) | `WKNavigationDelegate` policy hooks (Swift), plugs (server) |

Note the asymmetry that keeps this sane: **the app never talks to the server about
content** (that's the page's job, over LiveView), and **the page never talks to the
app about policy** (that's the envelope's job, over WebKit). Every message has exactly
one home, so "when things happen, all three parts are aware" falls out of routing,
not of broadcast — the server announces via patches + push_event, the bridge folds
both into `state`/`action`, and native reacts to one stream.

## 6. Managing a screen: lifecycle, history, and the screenshot question

**Lifecycle.** A screen is a small state machine driven by `ScreenEvent`:

```
loading ──state──► live ──configure(suspended)──► suspended
   │                │  ▲                              │
 failed◄──failed────┘  └──────state (resume+rejoin)───┘
   │                │
   └──retry──►      └──died──► reload same URL ──► loading
```

- `live → suspended`: fully-covered screens AND every screen of an invisible
  LANE (design doc §2 — tabs are lanes; switching suspends the outgoing lane's
  top and resumes the incoming one's). Socket disconnects; document and
  bridge stay warm.
- `created → warm-attached` (iOS): a push-born screen joins the key window
  invisibly at creation, because a windowless WKWebView defers first paint —
  which read as "slide over, then load." Screens render the moment they
  exist, not the moment they're presented; the representable adopts and
  un-hides the view on appearance.
- `suspended → live`: `configure({suspended: false})` → `connect()` → LiveView rejoins
  → `kind: "initial"` loading → fresh render. Staleness is impossible by construction.
- `died` (process reclaimed): reload the URL. Because the bridge is an
  `.atDocumentStart` user script, it comes back automatically with the new document.

**History and back.** One rule arbitrates the back affordance per screen:

> **If `webView.canGoBack`, back means web history; otherwise back means native pop.**

`WKBackForwardList` already interleaves document loads and LiveView pushState entries
in the right order, and LiveView already interprets popstate over its own entries
(kind 4) — including direction and scroll. The shell adds nothing: enable
`allowsBackForwardNavigationGestures` while `canGoBack`, hand the edge-swipe to the
navigation controller when it goes false. No shell-owned history, no off-by-one
between two stacks, nothing to desync.

**The screenshot question — yes, and precisely here.** Two moments need a bitmap of a
web view that cannot render one:

1. **Suspension cover.** A suspended screen's *process* can be reclaimed by iOS while
   covered. Popping back would flash white for the reload+rejoin. So: `takeSnapshot`
   at suspend time, lay the image over the web view on reveal, cross-fade out on the
   first post-resume `state` snapshot (the bridge's signal that content is settled).
   Same trick iOS itself uses in the app switcher.
2. **Push transition.** The pushed screen's web view has no first paint yet; its
   placeholder is its background color, and the *covering* animation runs over the
   outgoing screen's live surface — no snapshot needed there. Only the pop-after-
   process-death case above needs one.

Snapshots are ephemeral (memory cache, dropped on screen teardown or memory warning)
— never persisted. The persisted representation of a screen is its URL (§5 of the
design doc), full stop.

---

## 7. What the study changed in the main design

Recorded here so the docs stay honest about their order of authorship:

1. **Re-read trigger corrected.** The bridge keys on **`phx:navigate` + a debounced
   `MutationObserver`**, not `phx:page-loading-stop` — which never fires for
   back/forward (§2, trap 1).
2. **Link transport is knowable pre-click** via `data-phx-link`, so the bridge
   classifies activations up front instead of observing outcomes (§1).
3. **Screen-birth is now a closed set** — three events, enumerated in §4. The main
   doc's edge rules ("presentation resolves once", "a patching sheet stays a sheet")
   are theorems of it rather than free-standing rules.
4. **Back-gesture arbitration** added: `canGoBack` decides web-back vs native-pop —
   the shell owns no history of its own (§6).
5. **Snapshot-on-suspend** added to the suspension protocol; the screenshot cache has
   exactly one purpose (cover process death under suspension) and no persistence (§6).
6. **The bridge protocol is snapshot-based** (`state` as a whole, diffed natively),
   not event-per-change — DOM timing subtleties stay inside the bridge (§5).

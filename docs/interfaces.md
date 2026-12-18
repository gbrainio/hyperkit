# Hyperkit: the two transport interfaces

> **Status:** reference, checked against the code of release 0.36.5.
> **LiveView source references** (`live_socket.js:NNN`, `view.js`, `dom.js`) were
> taken against `phoenix_live_view` **1.1.31**. The Elixir package in this
> repository now locks **1.2.15**, so the line numbers may have moved. Re-verify
> them before leaning on one.

The shell sits on two interfaces: **LiveView's JS runtime** (navigation that never
touches HTTP) and **WebKit** (navigation that does). This document says what each
one fires, what each can and cannot see, and the narrow protocol between the page
script and the native side that everything above is built on.

The page script is `ShellBridge` (with `ShellLook` folded into it) plus a small
script that runs at the document's start (`ShellScreen.markScript`). The native
side is `ShellScreen.receive` and the `ShellScreenEvent` stream it feeds to
`ShellStackModel`.

---

## 1. How LiveView navigates

There are five navigation kinds, and they behave differently enough that the
shell must not blur them:

| # | kind | trigger | socket | history | document |
|---|---|---|---|---|---|
| 1 | **patch** | `<a data-phx-link="patch">` / `push_patch` | same LiveView, `handle_params` only | `pushState` (`live_socket.js:1069`) | untouched |
| 2 | **live redirect** | `<a data-phx-link="redirect">` / `push_navigate` | same socket, LiveView remounts (`replaceMain`) | `pushState` (`live_socket.js:1116`) | untouched |
| 3 | **document redirect** | plain `<a>`, `redirect(external:)`, or any live nav while the socket is down | `unload()`, a clean disconnect (`live_socket.js:247`) | browser-native | full load |
| 4 | **popstate** | back/forward through 1 or 2 | replays the stored kind: patch → `pushLinkPatch`, redirect → `replaceMain` (`live_socket.js:963-971`) | browser-native | untouched |
| 5 | **form submit** (non-phx) | plain `<form>` | `unload()` | browser-native | full load |

Facts with consequences:

- **LiveView owns `pushState`.** It stamps every entry with
  `{type: "patch"|"redirect", id, scroll, position}` and keeps its own position
  counter in `sessionStorage` to tell back from forward on popstate
  (`live_socket.js:936-949`). The shell never calls `pushState` itself.
- **Links carry their transport in the DOM.** `data-phx-link="patch|redirect"`
  (`constants.js:19`) marks a socket navigation; its absence means a document load.
  The bridge reads it before the click lands: a patch link is never pushed as a
  new screen, and on a wide window a patch link always stays in place.
- **Degradation to document loads is built in.** `pushHistoryPatch` and
  `historyRedirect` both fall back to `Browser.redirect(href)`, a full document
  load, when the socket is down (`live_socket.js:1041-1043, 1090-1092`). A
  suspended screen that somehow navigates stays correct, just slower.
- **Plain-anchor clicks disconnect cleanly first.** `isNewPageClick` (`dom.js:119`)
  → `unload()` → the socket closes before the document load starts. WebKit then
  sees an ordinary navigation. `e.defaultPrevented` short-circuits this check, so
  a bridge `preventDefault()` cancels the navigation, LiveView included.
- **LiveView's click listeners are bubble-phase on `window`**
  (`live_socket.js:975`). The bridge's click listeners are capture-phase on
  `window`, so they run strictly before LiveView's and can take an activation
  without patching LiveView.

## 2. What LiveView's runtime emits

| event | payload | fires on | source |
|---|---|---|---|
| `phx:navigate` (window) | `{href, patch: bool, pop: bool, direction: "forward"\|"backward"}` | every socket navigation: patch, live redirect, and popstate | `live_socket.js:950, 1078, 1126` |
| `phx:page-loading-start/stop` (window) | `{to, kind}`, kinds `"initial"`, `"patch"`, `"redirect"`, `"error"`, `"element"` | join, live navs, view crash, dropped socket | `view.js:1161, 1282; live_socket.js:1034` |
| `phx:<event>` (window) | whatever the server sent | every server `push_event` with no hook target | `live_socket.js:1025-1031` |

Two traps:

1. **`phx:page-loading-*` misses popstate.** The popstate handler calls
   `pushLinkPatch`/`replaceMain` directly, not wrapped in `withPageLoading`
   (`live_socket.js:958-971`). A shell keyed on page-loading events would miss
   every back/forward navigation. So the bridge re-reads on `phx:navigate`, and
   uses page-loading events only for the progress indicator.
2. **`phx:navigate` timing varies.** On patch it fires after the DOM is updated; on
   popstate it fires before `requestDOMUpdate` runs. The bridge waits a frame and
   50ms after the event before it reads. It also re-reads on a debounced
   `MutationObserver` (150ms) over the document, watching child lists and only
   these attributes: `aria-selected`, `aria-current`, `data-shell-tab`,
   `data-shell-tabs`, `data-shell-pane`. A `ResizeObserver` on the body re-reads
   when the page's height changes, and a change of `prefers-color-scheme` re-reads
   too.

`phx:page-loading-start` with `kind: "error"` is how LiveView says the socket
dropped and is on its way back. The script added at the document's start relays it as a `loading` message with
`reason: "error"`, and the screen counts it as loading, as any round trip, until
the stop. That is all: the page's own UI words the reconnect, and the shell's
bar says nothing of it. It does not mark the screen failed.

The `phx:<event>` dispatch is what makes the imperative channel real. The server
calls `push_event(socket, "shell-action", %{name: "..."})`, and the bridge hears
the window event `phx:shell-action`. It is the only `phx:` server event the
bridge listens for. In a plain browser nothing listens, and it is silently,
correctly, nothing.

## 3. What WebKit sees, and cannot see

| callback | tells the shell | what the shell does with it |
|---|---|---|
| `decidePolicyFor navigationAction` | URL, the action, target frame | Command-click asks the app for a new window. Every other main-frame URL goes through the stack's resolver (`ShellStackModel.decide`): same origin loads, another origin is external, a non-web scheme is dropped. A link that says `download` becomes a `.download`. |
| `decidePolicyFor navigationResponse` | status code and response headers | Three things only: `X-Shell-Minimum-Build` above this build cancels and shows the update card; a status of 400 or more while a restored place is loading drops that place; `X-Shell-Present` may present the URL as a sheet, popover or external page instead. Nothing else in the response is read. |
| `didStartProvisionalNavigation` / `didCommit` / `didFinish` | document load progress | loading UI; the handshake ack resets on commit; a committed foreign host is the captive-portal card |
| `didFailProvisionalNavigation` / `didFail` | DNS, offline, timeout, TLS | the offline card, or dropping a restored place that no longer loads |
| `webContentProcessDidTerminate` | renderer died | reload the URL. A fourth death within a minute stops and shows the offline card. |
| `WKScriptMessageHandler` (`shell`) | bridge messages | the whole content-side interface (§5) |
| `WKUIDelegate createWebViewWith` | a page asked for a new window (`target="_blank"`) | a new screen, or a new app window |

The blind spot that shapes the whole design: **WebKit has no delegate callback
for `pushState`.** Kinds 1, 2 and 4, most of the app, are invisible to
`WKNavigationDelegate`. The bridge is the only witness to LiveView navigation.
The shell does not observe `webView.url` at all.

WebKit facts the shell builds on:

- **User scripts re-inject on every document load.** `markScript` (the
  `shell-native`, `shell-toolbar` and `shell-panes` classes, `window.shellBus`,
  `__lvShellDeliver`) runs at `.atDocumentStart`, so the page's own chrome is
  hidden from its first frame. The bridge runs at `.atDocumentEnd`. Neither
  needs reinstalling after a kind 3 or 5 navigation; only the handshake resets,
  which is right for a new document.
- **WebKit's own back/forward swipe is off.**
  `allowsBackForwardNavigationGestures` is set to `false` on every screen. The
  way back is the shell's stack: the native ‹ and the navigation swipe.
- **`takeSnapshot`** is used for one thing: the picture viewer (`ShellPreview`)
  takes the part of the page a pressed picture occupies, so the viewer opens out
  of it.

## 4. What counts as going from one screen to another

The decision, at activation time (a capture-phase click, before LiveView or
WebKit act). A click with a modifier key or a button other than the main one is
left alone, as is anything not inside an `<a href>`.

```
click on <a href> (or a native tab, item, title or menu tap,
                   which clicks the page's own anchor)
│
├─ data-shell names push, sheet, popover, window, dismiss or external,
│  or the link has no data-shell and goes deeper (below)?
│  │
│  │  (on a wide window, a push to a sidebar row or a patch link
│  │   stays in place instead; in a split's sidebar pane, a row with
│  │   no data-shell, a patch too, is a push, for the main pane)
│  │
│  └─► preventDefault + stopPropagation; post `navigate`.
│      Native: dismiss closes the top (a sheet, popover, pushed screen
│      or drawer), or loads the link in place when there is nothing to
│      close. Anything else goes through the resolver first: another
│      origin, or a URL an interceptor claims, is handled there. What
│      is left opens as declared.
│
└─ otherwise (inline, the default) ─► the bridge does not touch the event.
   │
   ├─ data-phx-link present? ──► LiveView handles it (kinds 1/2/4).
   │                             Same screen, same web view, same socket.
   │
   └─ plain anchor ────────────► LiveView unload()s; WebKit asks
                                 decidePolicyFor navigationAction. Same
                                 origin loads in the SAME web view.
                                 Another origin is external.
```

**Deeper links.** A same-origin link with no `data-shell` is pushed when its
path has more segments than the current page's and shares the current page's
path (or its parent's) as a prefix: `/threads` to `/threads/7`. It is never
pushed when it has `download`, `target`, `data-method` or any `data-*-method`, a `#hash`,
`data-phx-link="patch"` or `data-phx-link-state="replace"`, or sits inside
`[data-shell-chrome]`, `[data-shell-tabs]` or `[data-shell-item]`. Say
`data-shell="inline"` on a deeper link that should load in place. See "Links with
no word" in the protocol.

**External.** "External" means `ShellConfiguration.externalLinks`. The default is
`.inAppBrowser`: on iOS an `SFSafariViewController` over the app. `.systemBrowser`
hands the URL to the system. On macOS external always goes to the person's
browser.

**A web popover with a page of its own.** A button with `popovertarget`,
`data-shell="popover"` or `"sheet"`, and `data-shell-href` is taken the same way:
the bridge cancels the click and posts `navigate` with that href.

Arrivals that do not start from a tap:

- **A response can present itself.** `X-Shell-Present: sheet` (or `popover`, or
  `external`) on a main-frame response reaches `decidePolicyFor
  navigationResponse`. If the stack takes it, the load is cancelled and the URL
  is presented as declared. A status code alone presents nothing.
- **A patch can never present itself.** Kinds 1, 2 and 4 stay in their screen:
  there is no response to carry a header, and the bridge does not cancel after
  the fact. A page's own `shell:present` meta or `data-shell-present` never
  opens a screen. It is read only inside a sheet or popover flow, where a page
  that does not declare the flow's presentation is the landing: the sheet or
  popover closes and the screen beneath loads it.
- **Native intents.** The tab bar at launch, a restored place, a deep link, a
  new window.

## 5. The narrow waist

The rule that keeps it narrow:

> **WebKit handles the envelope. The bridge handles the content. Native never parses
> HTML; JS never decides policy.**

The bridge reports what the page says and what the person did. Every decision
about what happens next is made in `ShellStackModel`.

### Up (JS → native)

Every message is posted to `window.webkit.messageHandlers.shell` with a `kind`.
`ShellScreen.receive` ignores a kind it does not know.

```
state    {url, values: {title, themeColor, present, <app keys>...},
          tabs, tabsHidden, header, menu, warm, themeColors,
          height, panes}
         A full snapshot of the page's declarations. A build of 0.38.3
         or earlier also sent `nav`, the raw phx:navigate detail, which
         native never read.

navigate {href, present, under, anchor}
         A link the bridge took (§4). present is push, sheet, popover,
         window, dismiss or external. under is data-shell-under (a deep
         link's declared parent) or null. anchor is "title" when the
         bar's title clicked the link, else null.

prewarm  {href}
         Finger-down on a link the click would push (§4): one that says
         push, or a deeper link with no word. Not in a sidebar pane, whose
         push takes the main pane in place. The stack may load it off
         screen before the click completes. A build of 0.38.3 or earlier
         sent it for a[data-shell="push"] only.

press    {href, present, under, share}
         Finger-down on a push, sheet or popover link: the link to
         preview if it is held. Only these get the system's callout. A
         build of 0.38.3 or earlier gave a window link the callout too
         and sent press for it, which native dropped.

action   {name}
         phx:shell-action from the server. Native passes the name, with
         no parameters, to ShellStackModel.handleAction, which today does
         nothing for any name.

loading  {on, reason}
         phx:page-loading-start (on: true, reason: LiveView's kind) and
         -stop (on: false). The screen is loading while one is on;
         nothing is drawn from it, and ShellScreen.drawn waits it out.
         "redirect" marks the screen as navigating. Posted by the script added at the
         document's start, not the bridge: a page's deferred scripts
         begin its first connection before the document's end. After a
         stop the bridge posts state again, and the screen is not drawn
         (ShellScreen.drawn) until it has.

heading  {visible, text}
         Whether the page's heading ([data-shell-heading], else the first
         drawn h1) is on screen. The bar shows the title once it is not.

mark     {image} | {src} | {text, bg, fg} | {}
         The header's [data-shell-mark], for the bar.

edge     {top}
         The page is (or is no longer) scrolled to its top.

scroll   {down}
         The page changed scroll direction past a threshold. The bar
         folds or unfolds.

feedback {style}
         A click on [data-shell-feedback]: the system's tap.

preview  {files, frames, at, picture, ...}
         From ShellLook: a picture or file link to open in the app's
         viewer. On a Mac, {kind: "preview", local, name, size} hands off a
         blob URL created by the page for a local File. The viewer revokes
         that URL after copying the file or ending the look.

bus      {to, name, detail}
         shellBus.post from a page in a pane of a wide window's split.
         Native routes it to the other panes of that window and nowhere
         else; files in detail arrive packed as base64.
```

An extension's messages carry the extension's own kind (`dictation`,
`purchases`). `receive` hands them to the extension before anything else. See
`docs/extensions.md`.

**Values cross the waist platform-neutral.** A query marked `kind: "color"` is
drawn into a 1×1 canvas and read back as sRGB bytes, then posted as
`rgb(r, g, b)`. Color-4 WebKit serializes computed styles and canvas
`fillStyle` in their authored space (oklch stayed oklch), so reading pixels is
the only normalisation that holds. The mark's colours are normalised the same
way, as `rgba(...)`. Native never parses CSS beyond hex and `rgb()`/`rgba()`.

`state` is a **full snapshot, not a delta.** It is sent at start, after
`phx:navigate` (a frame and 50ms later), and on the debounced observers in §2.
Native compares successive snapshots. Snapshots keep the bridge nearly stateless
and keep the DOM timing in §2 inside it.

`themeColor`, by default, is the body's computed background, else the html
element's, else `meta[name="theme-color"]`. The rendered background wins
because it cannot disagree with the page; the meta is the last resort for a page
whose backgrounds are transparent. (`ShellConfiguration` default queries.) The
`theme-color` metas are also sent apart, as `themeColors`, so the app can paint
its window before the next launch's first page.

On a live redirect (a `phx:navigate` that is not a patch) the bridge removes the
`shell:present` and `shell:sheet` metas first: they spoke for the page as
served, and a live redirect keeps the old `<head>`.

### Down (native → JS)

Native calls named functions with `evaluateJavaScript`. Each one clicks a real
anchor in the page, or sets something the page reads. None builds a URL.

```
__lvShellActivate(id)      a tab tapped: click [data-shell-tabs] [data-shell-tab=id]
__lvShellItem(id)          a bar item tapped: click the header's [data-shell-item=id]
__lvShellTitle()           the bar's title tapped: click the title's own link
__lvShellMenu(href)        a title-menu item chosen: click [data-shell-menu]'s link
                           with that href
__lvShellGo(href)          take the main pane somewhere in place: click a hidden
                           data-phx-link="redirect" anchor, as the page's own
                           link would be clicked
__lvShellAck(mode)         the handshake ack, after native chrome is drawn: adds
                           shell-toolbar, and shell-native / shell-drawer /
                           shell-pane classes by mode (nil, "drawer", "sidebar",
                           "inspector")
__lvShellDeliver(message)  a bus message for this pane's page: dispatched as a
                           shell:message window event
```

Plus two that are not functions of the bridge:

- **Insets.** `document.documentElement.style.setProperty` sets
  `--shell-inset-bottom` (the glass bar and keyboard) and `--shell-inset-top`
  (the toolbar over a split's column). The page pads by them.
- **Suspension.** `window.liveSocket && window.liveSocket.disconnect()` when a
  screen is covered or its tab is not shown, and `connect()` when it shows again.

A page that asks for performance reports also gets
`window.__shellProbe.report(...)` (`ShellProbe`).

### Native-internal: one event stream

`ShellScreen.receive` turns the messages that need the stack into one enum.
Messages that only change the screen's own drawing (`heading`, `mark`, `edge`,
`loading`, `press`, `feedback`, `preview`) are handled in the screen and set its
published properties.

```swift
public enum ShellScreenEvent {
  case state(ShellState)                        // bridge `state`
  case navigate(URL?, ShellPresentation, URL?)  // bridge `navigate`: href, present, under
  case prewarm(URL)                             // bridge `prewarm`
  case scroll(down: Bool)                       // bridge `scroll`
  case action(String, [String: String])         // bridge `action`
  case bus(to: String, name: String, detail: Any?) // shellBus.post
}
```

WebKit's side does not go through this enum. Policy questions need an answer at
once, so the screen asks the stack through closures: `navigationPolicy` (the
resolver, from `decidePolicyFor navigationAction`), `presentFromResponse`
(`X-Shell-Present`), `restoreFailed`, `openWindow`. Load failures and process
deaths stay in the screen as `loadFailure`, which draws the offline card.

Each side can be faked in tests: the contract tests feed `receive` a message
dictionary with no web view behind it.

### The three dispatchers

Three contexts, **server**, **WebKit page** and **Swift app**, and each pair has
one channel pair. Each context routes through one dispatcher:

| edge | → direction | ← direction | dispatcher |
|---|---|---|---|
| server ↔ page | HTML/patches (declarations) + `push_event` (imperatives) | link activations, form posts: ordinary hypermedia | LiveView itself; the shell adds nothing |
| page ↔ app | the messages above | the down-calls above | the bridge (JS) and `ShellScreen.receive` (Swift) |
| server ↔ app | response headers (`X-Shell-Present`, `X-Shell-Minimum-Build`), status while restoring | ordinary HTTPS loads in the web view | `WKNavigationDelegate` policy hooks (Swift) |

The asymmetry that keeps this sane: **the app never talks to the server about
content** (that is the page's job, over LiveView), and **the page never talks to
the app about policy** (that is the envelope's job, over WebKit, and the
resolver's).

## 6. Managing a screen: lifecycle and history

**Lifecycle.**

- **Loading → live.** The screen loads its URL. The first `state` makes it live,
  and the ack hands the page its chrome geometry.
- **Live → suspended.** A screen that is covered, and the top of a tab that is not
  shown, is told `liveSocket.disconnect()`. The document stays warm. Some screens
  stay connected though not shown (the screen to the left of a tab's root, the
  last few roots a tab has shown, a root on its way); the protocol's "Screens
  that are not showing" lists them.
- **Suspended → live.** `liveSocket.connect()`. LiveView rejoins and renders
  fresh, so a returning screen is never stale.
- **Warm-attached (iOS).** A prewarmed screen is put in the key window, nearly
  invisible, as soon as it is made, because a WKWebView with no window defers
  its first paint. It renders before it is presented.
- **Died.** The web process was reclaimed: reload the URL. The scripts come back
  with the new document. A fourth death within a minute shows the offline card.
- **Failed.** A provisional failure (offline, DNS, timeout) shows the offline
  card, whose Retry starts over.

**History and back.** WebKit's back/forward swipe is off on every screen. Back is
the shell's stack: the native ‹ and the navigation controller's swipe pop a
pushed screen. A screen that went somewhere inline has no web-history back of its
own; that is why a link to a deeper page is pushed by default (§4).

**Not built.** An earlier draft of this page proposed two things that the code
does not do:

1. *Back by web history while `canGoBack`*, with WebKit's swipe on while there is
   history. The swipe is off unconditionally: with it on, it slid over WebKit's
   stale snapshot of the previous page, went back while a slow link was still
   loading, and after an account switch walked into the old account's pages.
2. *A snapshot on suspend*, laid over a screen whose process died while covered.
   Suspension only disconnects and reconnects the socket. A screen whose process
   died reloads its URL.

---

## 7. What the study changed

Recorded so the docs stay honest about their order:

1. **Re-read trigger.** The bridge keys on **`phx:navigate` + a debounced
   `MutationObserver`**, not `phx:page-loading-stop`, which never fires for
   back/forward (§2, trap 1). A stop is read too, as one more reason to
   read the page again, never the only one.
2. **Link transport is knowable before the click** via `data-phx-link`, so the
   bridge classifies an activation up front instead of watching what happens (§1).
3. **Screen-birth is a short list**, given in §4: a link the bridge took, a
   response that presents itself, or a native intent.
4. **The bridge protocol is snapshot-based** (`state` as a whole, compared
   natively), not one message per change, so DOM timing stays inside the bridge
   (§5).
5. Back by web history and a snapshot on suspend were proposed here and not built
   (§6).

# Hyperkit

Native chrome for Phoenix LiveView apps on iOS, iPadOS and macOS. Your pages stay
HTML in a web view. The frame around them (tab bar, navigation stack, sheets,
toolbar, back button) is drawn by SwiftUI, from what the server says in the page.

> **The web view stays. Only the chrome goes native.**
> **The server declares its chrome. The client renders it. The client never routes.**

There is no route table in the app and no path configuration file to keep in step
with the server. A declaration travels with the response it describes, so shipping a
new screen is a deploy, not an App Store review.

Hyperkit runs iPhone, iPad and Mac apps in production today. It is early: the API will move, and the examples in the code
comments still read like the app it grew up in.

## Start with a prompt

Paste [PROMPT.md](PROMPT.md) into the coding agent you use, in your web app's
repository. It reads this guide and the protocol, marks up the navigation you
already render, makes the Xcode project, and checks the result in the simulator
and in a browser.

## Requirements

- iOS 26 / macOS 26, Swift 6.2 toolchain
- A server-rendered app. It is written against Phoenix LiveView 1.1 (it listens for
  LiveView's `phx:*` events to follow navigation that never touches HTTP), and plain
  server-rendered pages work the same way.

## Install

```swift
.package(url: "https://github.com/hyperkitapp/hyperkit", from: "0.36.0")
```

## The app

```swift
import SwiftUI
import Hyperkit

@main
struct MyApp: App {
    @StateObject private var app = AppModel()

    var body: some Scene {
        WindowGroup { ShellStack(model: app.stack) }
    }
}

@MainActor
final class AppModel: ObservableObject {
    let stack: ShellStackModel

    init() {
        var configuration = ShellConfiguration()
        // What your server looks for in the user agent to know it is the app.
        configuration.userAgentProduct = "MyAppShell"
        configuration.build = 14
        // Where a link that leaves your origin goes on a Mac, and on iOS when
        // externalLinks is .systemBrowser (iOS opens Safari's in-app browser
        // by default). Without it, such a link does nothing there.
        #if os(macOS)
        configuration.openExternally = { NSWorkspace.shared.open($0) }
        #else
        configuration.openExternally = { UIApplication.shared.open($0) }
        #endif
        stack = ShellStackModel(
            origin: URL(string: "https://example.com")!,
            configuration: configuration)
        stack.start()
    }
}
```

Name the product and build in the configuration you pass to `ShellStackModel.init`:
the first screen is made there, and a web view's user agent is fixed when it is made.

One model drives one window. A second window on the same model takes the web views
from the first.

For several windows (Command-N on a Mac), give each window its own model, made in
the window's content. Cookies are shared by every web view, so every window is
signed in; web views are not. With `configuration.openWindow` set, the app is
handed a `ShellWindowRequest` whenever a page asks for a window, and hands it
back whole to the new window's model (`open(_:)`). A request says what kind of
window it is:

- `main`: the app again, at that page. What a Command-click (or a middle
  click) on a same-origin link opens, as a browser opens a window.
- `page`: one page that stands by itself, for a link that says
  `data-shell="window"`. It is a sheet that is a window: no sidebar, no tabs,
  nothing remembered for the next launch. `dismiss` closes it, and a link that
  leads out of its flow opens in the window that asked for it. Give it a scene
  of its own, so it has its own size:

```swift
@main
struct MyApp: App {
    var body: some Scene {
        WindowGroup { AppWindow(request: nil) }                    // a launch, Command-N
        WindowGroup(for: ShellWindowRequest.self) { $request in    // a page asked
            AppWindow(request: request)
        }
        .defaultSize(width: 560, height: 720)
    }
}

struct AppWindow: View {
    let request: ShellWindowRequest?
    @Environment(\.openWindow) private var openWindow
    @State private var stack: ShellStackModel?

    var body: some View {
        Group { if let stack { ShellStack(model: stack) } }
            .onAppear {
                guard stack == nil else { return }
                var configuration = ShellConfiguration()
                configuration.userAgentProduct = "MyAppShell"
                configuration.openExternally = { NSWorkspace.shared.open($0) }
                configuration.openWindow = { openWindow(value: $0) }
                let model = ShellStackModel(origin: URL(string: "https://example.com")!,
                                            configuration: configuration)
                if let request { model.open(request) } else { model.start() }
                stack = model
            }
    }
}
```

A cold start opens where the app was left: the root of the tab that was showing
and up to three screens pushed over it (docs/protocol.md, "Where a launch opens").
The model keeps them in its `defaults` under `hyperkit.v2.rememberedRoot` (a URL
string) and `hyperkit.v2.rememberedPath` (an array of URL strings, bottom first),
and the last page's theme colours under `hyperkit.v2.themeColors ` followed by the
origin. Every window's model uses the same keys, so a cold start opens at the place
the last window remembered. Give a window's model its own `defaults` to keep them
apart.

**The keyboard's bar.** WebKit puts a bar of previous, next and done over the
keyboard when a field in a page is typed in. `configuration.formAccessoryBar = false`
takes it off on iPhone and iPad, for apps whose pages are conversations or
single fields. The default leaves WebKit as it comes.

A server behind HTTP Basic authentication is answered by
`configuration.authenticate`, asked only for challenges from the origin. Nil keeps
WebKit's default handling:

```swift
configuration.authenticate = { challenge in
    if let saved = URLCredentialStorage.shared.defaultCredential(for: challenge.protectionSpace),
       challenge.previousFailureCount == 0 {
        return (.useCredential, saved)
    }
    return (.performDefaultHandling, nil) // or ask the person, then store it
}
```

A self-hosted server with a certificate of its own (self-signed, known by a
pin of its key) is trusted by `configuration.trustServer`, asked only for the
origin's certificate over https: true trusts it, false refuses the
connection, nil leaves it to the system. Pages, fetches, WebSockets and
downloads from the origin are all asked:

```swift
configuration.trustServer = { trust, origin in
    guard let pin = keptPin(for: origin) else { return nil } // a CA's certificate
    return pinOfLeafKey(trust) == pin
}
```

`stop()` is the mirror of `start()`: the network monitor stops, every screen stops
loading and lets go of its connection, and any sheet or popover closes. A stopped
model is done. To point the app at another origin, stop the model and make a new
one for that origin; the shared cookie store is kept.

## The server

Every declaration is an attribute, a meta tag or a response header that a browser
ignores. The same page works in Safari with nothing native around it.

A tab bar is your own `<nav>`:

```html
<nav data-shell-tabs>
  <a href="/inbox"    data-shell-tab="inbox"    data-shell-icon="bubble" aria-current="page">Inbox</a>
  <a href="/settings" data-shell-tab="settings" data-shell-icon="gear">Settings</a>
</nav>
```

The app draws it as a glass tab bar. Each tab is its own navigation stack: a tap on
a native tab shows that tab's stack, and loads the anchor's `href` the first time.

How a link opens is the link's word:

```html
<a href="/threads/7" data-shell="push">Thread</a>
<a href="/settings/billing" data-shell="sheet">Billing</a>
<a href="https://example.org" data-shell="external">Docs</a>
<a href="/threads" data-shell="dismiss">Cancel</a>
```

Or the response's, or the destination page's:

```
X-Shell-Present: sheet
```

```html
<meta name="shell:present" content="sheet">
```

Link beats header beats meta.

Every page of a flow shown in a sheet declares `sheet`. A page that does not is taken
as the flow's landing: the sheet closes and the screen beneath loads it.
A landing that declares `push` and lies beneath that screen's page is pushed over
it instead. A popover whose pages declare `popover` lands the same way.

### Vocabulary

| Declaration | Where | Says |
|---|---|---|
| `data-shell-tabs`, `data-shell-tab`, `data-shell-icon` | a `<nav>` and its links | the tab bar |
| `data-shell-icon="<name>"` | a tab link | a name from the app's map (`bubble`, `gear`), or else an SF Symbol's own name (`folder`); anything else is a circle |
| `data-shell-root`, `data-shell-section`, `data-shell-place`, `data-shell-section-icon` | a tab link | the tab's root page, and how a wide window and a phone word it |
| `data-shell-account` | a tab link | the tab is the person, drawn apart from the sections |
| `<meta name="shell:account">` | the page | whose pages these are, so an account switch keeps each account's tabs |
| `data-shell="push \| sheet \| popover \| window \| dismiss \| external \| inline"` | a link | how the navigation is presented (`root` is reserved and loads in place) |
| an `<img>` not in a link or button (nothing to declare; `alt=""` keeps one out) | the page | tapped, the system's viewer shows it, its largest `srcset` candidate behind it and the page's other pictures in the row ([pictures and files](docs/protocol.md)) |
| `data-shell-under` | a `push` link | the screen that belongs beneath a deep link |
| `data-shell-share="<url>"` | a `push`, `sheet` or `popover` link | a file the link stands for: held, the link's menu offers it to the share sheet |
| `data-shell-warm` | a `popover` or `sheet` link | keep its page loaded and connected, so it shows at once ([warm screens](#warm-screens)) |
| `X-Shell-Present` | response header | presentation, decided before the page renders |
| `data-shell-present`, `<meta name="shell:present">` | the page | presentation, for navigation with no HTTP response |
| `<meta name="shell:sheet" content="fit">`, `data-shell-sheet="fit"` | a page shown in a sheet | a sheet only as tall as the page, rather than the full one |
| `<meta name="shell:title">` | the page | the bar's title (falls back to `<title>`) |
| `data-shell-chrome="header"`, `data-shell-title`, `data-shell-subtitle`, `data-shell-item`, `data-shell-label`, `data-shell-mark` | the page's own header | the bar's title, the picture beside it, and the toolbar items the app draws in its place |
| `data-shell-menu` | a `<nav>` of links (optionally `role="group"` sections) | a native menu under the bar's title; a title that is a link is a button that clicks it |
| `data-shell-heading` | the page | the large title (with none, the first visible `<h1>`) |
| `data-shell-sidebar` | the page's own sidebar | on a wide window its links switch the detail in place instead of pushing (the id `facet-rail` is read the same way, as legacy) |
| `data-shell-inspector` | the page's own trailing column | with `data-shell-pane`, a wide window draws it as the split's trailing column (below, "Panes") |
| `X-Shell-Minimum-Build` | response header | the oldest app build the server still serves |

The native chrome is tinted with the page's CSS `accent-color` on `:root`, when it
sets one.

In a phone-shaped window (an iPhone, or an iPad window under 768px; never a Mac) the app adds a `shell-native` class to `<html>`
as each document starts, and sets `--shell-inset-bottom` to the height the tab bar
covers (`0px` where no bar covers the screen, as in a sheet). Every window the app opens gets `shell-toolbar`. Hide your web chrome under
those classes: the app draws the bar on every window, at every width, and the
page draws none of its own (`.shell-toolbar [data-shell-chrome] { display: none; }`).

A screen that is covered or in a hidden tab is disconnected from LiveView and
reconnected when it shows again, except the few the app keeps connected on
purpose: warm screens, the drawer, and the last few tab roots (the protocol's
section 5 lists them). That reads `window.liveSocket`, so keep the
LiveView socket there, as a generated Phoenix app does.

Unknown values degrade to an ordinary page load. An old app against a new server is
a working browser.

## Warm screens

A warm screen is one of your own pages, kept loaded and connected before anyone
asks for it, so that when it is asked for it opens at once.

It is for the popover, menu or sheet that should be your web UI and not a native
copy of it: the switcher, the account menu, the composer. Because it is your page,
it looks and behaves exactly as it does on the web, with its own icons, groups and
animation, and there is no second implementation in Swift to keep in step. Because
the app has already loaded it, it opens with no load and no spinner, and because
its LiveView socket is up, it is current when it shows.

The switcher under the bar's title is the worked example. The title is a link to
the switcher's page, presented as a popover and kept warm:

```html
<header data-shell-chrome="header">
  <a href="/agents" data-shell="popover" data-shell-warm data-shell-title>Ada</a>
</header>
```

The switcher's page says it is a popover, and its links are ordinary links:

```html
<meta name="shell:present" content="popover">
<a href="/agents/1">Ada</a>
<a href="/agents/2">Grace</a>
```

A tap on the title shows the popover under it at once, a popover on a phone too,
sized to the page. Choosing an agent closes it, and the screen beneath shows that
agent in place, so the stack does not grow.

The rules:

- One warm screen per address, shared by every page that asks for it.
- At most two are kept, the top screen's first.
- Same origin only.
- Dropped when no page on the stack asks for it any more; kept ready after it
  closes, and loaded back at its own address if the person went elsewhere in it.
- Not a screen of the stack until it is shown: it is never the top screen, the bar
  never reads it, and nothing inside it can open a browser or a presentation.

The cost is a web view and a live connection kept open for each one, which is why
the number is capped and why one goes when nothing asks for it.

A browser ignores `data-shell-warm`: the link is a link to `/agents`. An app on
0.2.0 or earlier ignores it too and loads the popover when the title is tapped.

On a wide window a column of the page can be a native one instead: see
[Panes](#panes), next.

## Panes

A Mac's window, or an iPad's at full width, can draw your sidebar and your
trailing column natively: the platform's split view, a sidebar a person drags
wider and folds away, an inspector with its own show and hide, and the window's
toolbar over all three. Each column is a web view of its own, your page at its
own address. Say so on the columns you already render:

```html
<aside data-shell-sidebar data-shell-pane="/threads">…</aside>
<main>…</main>
<aside data-shell-inspector data-shell-pane="/threads/7/details">…</aside>
```

```css
html.shell-panes [data-shell-pane] { display: none; }
```

A phone and a browser are unchanged: the page lays its columns out itself.

**This is a leaky abstraction, and you pay for it in your templates.**
Everywhere else Hyperkit takes one page and works out the rest. Here, to get a
native sidebar, your server has to be able to render the sidebar on its own,
apart from the page beside it, and the same for the inspector. A sidebar that
reads the page's own data (the record in view, the filters) has to learn it
another way: from the session, its own queries, or the main pane over the bus.
Ask of each column whether it can render without the page it stands beside.
It is a real price, paid once, and a window that resizes, folds and looks like
the platform's own is worth it.

There are two ways to pay:

- **Its own page.** Give the column an address that renders that column and
  nothing else. The sidebar stays loaded while the main pane moves, and nothing
  is drawn twice. This is the one to aim for.
- **The same page, shown in part.** `data-shell-pane` with no value: the pane
  loads the page again and shows only that column. Nothing in your templates
  moves, but the whole page is drawn once per pane. Fine for an inspector that
  follows the page anyway; a poor sidebar.

A row in the sidebar takes the main pane to its link, in place. The inspector
follows the main page: it goes wherever the main page's `data-shell-pane` for
it says, and closes when it says none. As the window narrows the inspector
gives way first, then the sidebar, and they come back as it widens.

A sidebar pane's page may declare items in its header (`data-shell-item`), and
the app draws them in the toolbar over the sidebar: the button that makes a new
one of what it lists. The pane is marked `shell-pane-items` then, so the page
hides its own copy.

**The bus.** Panes talk on the device, with no server between them:

```js
shellBus.post("main", "files", {row: "r7", files: droppedFiles})

addEventListener("shell:message", e => {
  const {from, name, detail} = e.detail
})
```

Files travel as files (up to 32 MB a message). The app posts `"main"`
`{url}` to the sidebar and the inspector whenever the main pane moves (and on
a phone to the drawer, which is the sidebar there), so a sidebar can light its
current row; `shellBus.last.main` has it for a listener
that came late. Your server's own push (LiveView, PubSub, Turbo Streams)
stays the bus for what is true; this one is for what happens in a moment on
one device, a file dropped on a sidebar row and handed to the main pane's form.

The whole contract, with what an old app and a browser do, is in
[docs/protocol.md](docs/protocol.md), under "Panes" and "The bus between
panes".

## Dictation

In an app whose Info.plist has `NSMicrophoneUsageDescription`, a page can turn
speech into text with the device's own speech models: `window.shellDictation.start()`, and the words
arrive as `shell:dictation` window events while the person talks, with how loud
they are for a microphone that moves. A browser has no `window.shellDictation`,
so a page offers it only where it is. A Mac app also needs the audio-input
entitlement. The
events and what each says are in [docs/protocol.md](docs/protocol.md), under
"Dictation".

## Purchases

A page can sell through the App Store: `window.shellPurchases.products(ids)`
for what the store says of the product ids the server names (names and
prices in the customer's language and currency), `buy(id)` for the system's
sheet, `current()` and `restore()` for what the customer already has. The
app knows no product and unlocks nothing: a purchase comes back as the
transaction Apple signed, and the server verifies it. A browser has no
`window.shellPurchases`, so a page sells its own way there. The methods and
events are in [docs/protocol.md](docs/protocol.md), under "Purchases".

## Phoenix helpers

[`elixir/`](elixir/README.md) is a small Elixir package for the server's side:
whether a request or a LiveView is from the app and which build, a plug that
keeps the performance probe's reports, function components for the tabs, the
header, the title's menu, the panes and the probe's meta tags, the
`X-Shell-Present` and `X-Shell-Minimum-Build` headers, and pictures served at
the size the screen needs. The markup needs none of it.

```elixir
{:hyperkit, github: "hyperkitapp/hyperkit", sparse: "elixir", tag: "0.38.14"}
```

## Agent skills

[`skills/`](skills/) holds procedures for a coding agent, one folder each with a
`SKILL.md`. They point at this guide and the protocol rather than repeat them:

- `hyperkit-adopt`: the order of work for a new app, and the usual traps.
- `hyperkit-warm-screens`: a switcher or menu that is a web page and opens at once.
- `hyperkit-held-links`: links that preview where they go when pressed and held.
- `hyperkit-self-hosted`: an app whose server address the person types.
- `hyperkit-mac-windows`: several windows, one model each.
- `hyperkit-verify`: the check in a simulator and a browser before calling it done.
- `hyperkit-extension`: adding to what the app offers pages (dictation is the first, purchases the second), and the traps it found.
- `hyperkit-debug`: finding whether a fault is the page's or the frame's.
- `hyperkit-perf`: a screen that drags: the probe's reports, its heat map, and what fixes each kind of cost.
- `hyperkit-ship`: TestFlight builds with Xcode Cloud.

Copy or link the folders into your agent's skills folder (for Claude Code,
`.claude/skills/` in your repository or `~/.claude/skills/`). [PROMPT.md](PROMPT.md)
is still the one-paste start; it does not need them.

## Docs

- The site: [hyperkit.app](https://hyperkit.app/), from `site/`.

- [docs/protocol.md](docs/protocol.md): what a server says and what the app does with
  it, for Rails, Laravel or any server that is not Phoenix.

- [docs/interfaces.md](docs/interfaces.md): the two transports (LiveView's JS runtime
  and WebKit), what each fires and what each cannot see.

Comments in the source cite a "design doc" by section. That document is not
published yet.

## Tests

```bash
swift test
cd elixir && mix test   # the Phoenix helpers
```

The contract tests pin what the bridge reports and how the stack resolves it.

## License

MIT

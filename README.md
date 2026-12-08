# Hyperkit

Native chrome for Phoenix LiveView apps on iOS, iPadOS and macOS. Your pages stay
HTML in a web view. The frame around them (tab bar, navigation stack, sheets,
toolbar, back button) is drawn by SwiftUI, from what the server says in the page.

> **The web view stays. Only the chrome goes native.**
> **The server declares its chrome. The client renders it. The client never routes.**

There is no route table in the app and no path configuration file to keep in step
with the server. A declaration travels with the response it describes, so shipping a
new screen is a deploy, not an App Store review.

Hyperkit was built for [GBrain](https://gbrain.io)'s iPhone, iPad and Mac apps and is
what they run on. It is early: the API will move, and the examples in the code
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
.package(url: "https://github.com/gbrainio/hyperkit", from: "0.2.0")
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
        // How a link leaves the app. Nothing opens until this is set.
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
the window's content, and pass `start(at:)` the URL a window was opened for.
Cookies are shared by every web view, so every window is signed in; web views are
not. With `configuration.openWindow` set, Command-click (or a middle click) on a
same-origin link opens that page in a new window, as a browser does:

```swift
@main
struct MyApp: App {
    var body: some Scene {
        WindowGroup(for: URL.self) { $url in AppWindow(url: url) }
    }
}

struct AppWindow: View {
    let url: URL?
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
                if let url { model.start(at: url) } else { model.start() }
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
| `data-shell="push \| sheet \| popover \| dismiss \| external \| root \| inline"` | a link | how the navigation is presented |
| `data-shell="preview"` | a link to a file (a picture, a PDF) | the system's viewer (Quick Look) shows it, with every other `preview` link's file in the page beside it |
| `data-shell-under` | a `push` link | the screen that belongs beneath a deep link |
| `data-shell-share="<url>"` | a `push`, `sheet` or `popover` link | a file the link stands for: held, the link's menu offers it to the share sheet |
| `data-shell-warm` | a `popover` or `sheet` link | keep its page loaded and connected, so it shows at once ([warm screens](#warm-screens)) |
| `X-Shell-Present` | response header | presentation, decided before the page renders |
| `data-shell-present`, `<meta name="shell:present">` | the page | presentation, for navigation with no HTTP response |
| `<meta name="shell:sheet" content="fit">`, `data-shell-sheet="fit"` | a page shown in a sheet | a sheet only as tall as the page, rather than the full one |
| `<meta name="shell:title">` | the page | the bar's title (falls back to `<title>`) |
| `data-shell-chrome="header"`, `data-shell-title`, `data-shell-subtitle`, `data-shell-item`, `data-shell-label` | the page's own header | toolbar items the app draws in its place |
| `data-shell-menu` | a `<nav>` of links (optionally `role="group"` sections) | a native menu under the bar's title; a title that is a link is a button that clicks it |
| `data-shell-heading`, `data-shell-mark` | the page | the large title, and the picture beside the bar's title |
| `data-shell-sidebar` | the page's own sidebar | on a wide window its links switch the detail in place instead of pushing (the id `facet-rail` is read the same way, as legacy) |
| `data-shell-inspector` | the page's own trailing column | a window whose toolbar lies over the page centres its title between the sidebar and this |
| `X-Shell-Minimum-Build` | response header | the oldest app build the server still serves |

The native chrome is tinted with the page's CSS `accent-color` on `:root`, when it
sets one.

In a phone-width window (under 768px) the app adds a `shell-native` class to `<html>`
as each document starts, and sets `--shell-inset-bottom` to the height the tab bar
covers (`0px` where no bar covers the screen, as in a sheet). Every window the app opens gets `shell-toolbar`. Hide your web chrome under
those classes. A wide window keeps the page's own masthead and rails.

A screen that is covered or in a hidden tab is disconnected from LiveView and
reconnected when it shows again. That reads `window.liveSocket`, so keep the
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

Not there yet: on a wide window (a Mac, an iPad in landscape) the same warm screen
as the window's leading column, beside the page, with the platform's sidebar
toggle. Today a wide window shows the popover under the title, like a phone, and
the page keeps its own sidebar. The full rules are in
[docs/protocol.md](docs/protocol.md), under "Keeping a destination ready".

## Dictation

In an app whose Info.plist has `NSMicrophoneUsageDescription`, a page can turn
speech into text with the device's own speech models: `window.shellDictation.start()`, and the words
arrive as `shell:dictation` window events while the person talks, with how loud
they are for a microphone that moves. A browser has no `window.shellDictation`,
so a page offers it only where it is. A Mac app also needs the audio-input
entitlement. The
events and what each says are in [docs/protocol.md](docs/protocol.md), under
"Dictation".

## Phoenix helpers

[`elixir/`](elixir/README.md) is a small Elixir package for the server's side:
whether a request or a LiveView is from the app and which build, a plug that
keeps the performance probe's reports, the probe's meta tags as a component,
and pictures served at the size the screen needs. The markup needs none of it.

```elixir
{:hyperkit, github: "gbrainio/hyperkit", sparse: "elixir", tag: "0.14.0"}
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
- `hyperkit-extension`: adding to what the app offers pages (dictation is the first), and the traps it found.
- `hyperkit-debug`: finding whether a fault is the page's or the frame's.
- `hyperkit-perf`: a screen that drags: the probe's reports, its heat map, and what fixes each kind of cost.
- `hyperkit-ship`: TestFlight builds with Xcode Cloud.

Copy or link the folders into your agent's skills folder (for Claude Code,
`.claude/skills/` in your repository or `~/.claude/skills/`). [PROMPT.md](PROMPT.md)
is still the one-paste start; it does not need them.

## Docs

- The site: [gbrainio.github.io/hyperkit](https://gbrainio.github.io/hyperkit/), from `site/`.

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

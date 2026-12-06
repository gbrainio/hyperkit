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
.package(url: "https://github.com/gbrainio/hyperkit", from: "0.1.2")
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

Every window remembers its place under the same key, so a cold start opens at the
place the last window remembered. Give a window's model its own `defaults` to keep
them apart.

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
| `data-shell-under` | a `push` link | the screen that belongs beneath a deep link |
| `data-shell-warm` | a `popover` or `sheet` link | keep its page loaded and connected, so it shows at once |
| `X-Shell-Present` | response header | presentation, decided before the page renders |
| `data-shell-present`, `<meta name="shell:present">` | the page | presentation, for navigation with no HTTP response |
| `<meta name="shell:title">` | the page | the bar's title (falls back to `<title>`) |
| `data-shell-chrome="header"`, `data-shell-title`, `data-shell-subtitle`, `data-shell-item`, `data-shell-label` | the page's own header | toolbar items the app draws in its place |
| `data-shell-menu` | a `<nav>` of links (optionally `role="group"` sections) | a native menu under the bar's title; a title that is a link is a button that clicks it |
| `data-shell-heading`, `data-shell-mark` | the page | the large title, and the picture beside the bar's title |
| `data-shell-sidebar` | the page's own sidebar | on a wide window its links switch the detail in place instead of pushing (the id `facet-rail` is read the same way, as legacy) |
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
```

The contract tests pin what the bridge reports and how the stack resolves it.

## License

MIT

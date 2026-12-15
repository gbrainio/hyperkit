# Hyperkit and Hotwire Native, side by side

Both keep your pages as HTML in a web view and draw a native frame around
them. They differ in who decides what that frame is: the app, or the page.

Hotwire Native is the mature one. It runs on iOS and Android, it has years
of production use behind it, and Rails has helpers for it. Hyperkit is new,
runs only on Apple's platforms, and was written against Phoenix LiveView
first. What follows is where the two designs part ways, so you can tell
which one fits your app.

## At a glance

| | Hotwire Native | Hyperkit |
|---|---|---|
| Platforms | iOS, Android | iOS, iPadOS, macOS |
| How a screen is presented | A path configuration: URL patterns mapped to a presentation, bundled with the app and fetched from the server | The link says it, or the response before the page renders: `data-shell="sheet"`, `X-Shell-Present: sheet` |
| The tab bar | Defined in Swift and Kotlin | A `<nav data-shell-tabs>` the server renders, and can render differently per person |
| A native toolbar button | A bridge component: a Stimulus controller, a Swift class and a Kotlin class | `data-shell-item` and `data-shell-icon` on a link or button |
| Sidebars, inspectors, Mac windows | Up to you, in native code | Declared by the page |
| The contract | Library behaviour, documented per platform | [One protocol page](../../../docs/protocol.md), with a contract test for each behaviour and a rule that no name on the wire changes |
| Server | Any, with the most help in Rails | Any, with the most help in Phoenix |

## Two routers or one

A Hotwire Native app has two routers. The server has its routes, and the app
has a path configuration that matches URLs against patterns to decide
whether each one pushes, opens as a modal, or does something else. The
configuration can be fetched from the server, so changing it does not need
a release, but it is still a second table that has to agree with the first.

Hyperkit has one. The declaration travels with the response it describes. A
link that should open as a sheet says so:

```html
<a href="/billing" data-shell="sheet">Billing</a>
```

A response can say it before the page renders, with `X-Shell-Present:
sheet`. The app keeps no list of URLs. When a new screen ships, its presentation ships with it.

## Native code or none

In Hotwire Native, anything beyond the stack and modals is native code.
Tabs are a Swift model and a Kotlin model. A button in the navigation bar is
a bridge component, written three times. That is a sound design when a
native team owns the app, and a slow one when the web team does.

In Hyperkit, the frame is all declared. The tab bar is a `<nav>`:

```html
<nav data-shell-tabs>
  <a href="/inbox" data-shell-tab="inbox" data-shell-icon="bubble">Inbox</a>
  <a href="/settings" data-shell-tab="settings" data-shell-icon="gear">Settings</a>
</nav>
```

A toolbar button is a link with a role and an icon. A sidebar is an element
marked as one. None of it needs a line of Swift beyond the app's origin, and
a browser ignores every attribute, so the page is still a page.

The trade is reach. Hyperkit draws exactly what its vocabulary covers. When
you need something it does not have, you write an extension in Swift, or
you ask for the vocabulary to grow.

## Which to use

Use Hotwire Native if you need Android, if you are on Rails and want the
most help, or if a native team will own the app and wants that control.

Use Hyperkit if your app is for Apple's platforms, if you want the Mac and
the iPad's split view without writing them, and if you would rather the web
team ship the whole app with a deploy.

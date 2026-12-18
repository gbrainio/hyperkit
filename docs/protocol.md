# The Hyperkit protocol

What a server says, and what the app does with it. This page is for anyone
putting Hyperkit in front of a server that is not Phoenix: Rails, Laravel,
Django, or plain HTML from anywhere.

The protocol is HTML attributes, meta tags, response headers and four window
events. Nothing in it is specific to Elixir. A server needs no library to speak
it, only templates.

**What has been run.** Phoenix LiveView 1.1 is the only server Hyperkit has
shipped against. The Rails and Laravel sections below are written from the
protocol and have not been run in an app yet. If you try one, an issue saying
what happened is the most useful thing you can send.

## 1. The shape

The app is a native frame around web views. Each screen is a web view showing
one of your pages. The frame (tab bar, navigation stack, sheets, toolbar) is
drawn by SwiftUI from what the page and its response declare.

Two rules hold everywhere:

- **The server declares, the client renders.** The app has no route table. It
  only ever opens a link the server sent.
- **A browser ignores all of it.** Every declaration is inert in Safari, so one
  set of templates serves the app and the web.

There are two ways a declaration reaches the app:

| Transport | Carries | Read by |
|---|---|---|
| The HTTP response | `X-Shell-*` headers | WebKit's navigation delegate, before the page renders |
| The document | `data-shell-*` attributes, `<meta name="shell:*">` | a script the app injects into every page |

A server that only does full page loads needs nothing more than this. Section 5
covers pages that change without a page load.

## 2. Knowing a request is from the app

The app appends `<Product>/<build>` to the web view's user agent. The product
is yours to name (`configuration.userAgentProduct`), the build is an integer
(`configuration.build`). Unset, they are `Hyperkit` and `0`. An app that
sets both says:

```
Mozilla/5.0 (iPhone; ...) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 MyAppShell/14
```

On an iPad the word `iPad` follows the build (`MyAppShell/14 iPad`): its web
view asks for pages as a Mac would and says `Macintosh`, so that word is the
only way a server can tell the tablet from a computer.

Use it to leave something out of the app's pages or to read the build. Do not
use it to decide whether to send declarations: send them always.

The app marks the document so CSS can tell where it is:

| On `<html>` | When | Use it to |
|---|---|---|
| `shell-toolbar` class | every window the app opens: the app always draws the bar, its title and its buttons, on every platform and at every width. A page never draws its own top in the app (0.36.0; earlier an app could leave an iPad's wide window to the page, `widePageChrome`) | hide every part of your chrome the app draws: `.shell-toolbar [data-shell-chrome] { display: none; }` |
| `shell-native` class | a phone-shaped window: on an iPhone always, at any width, and on an iPad a page under 768px, set as the document starts and kept in step with the width. Never on a Mac: its windows have a toolbar at any width, and so does a narrow pane of its split (0.31; earlier builds marked a Mac window under 768px too). A build of 0.38.2 or earlier did not mark an iPhone on its side, 768px or wider | lay the page out for a phone's bar and tab bar |
| `shell-panes` class | a wide window, which draws the page's panes natively (below, "Panes"): on a Mac every page at any width, on an iPad a page 768px and up, on an iPhone never | hide the page's own copy of each pane |
| `shell-drawer` class | a phone screen whose list is shown as a drawer | lay the list out for the drawer |
| `--shell-inset-top` | in a pane of a split (below, "Panes"), which runs to the top of its column as the platform's own columns do: the height of the toolbar over it. `0px` or unset for the main page, which ends under the bar (0.36.0; earlier a Mac's main page could run under it, `pageUnderBar`) | keep a pane's content clear of the bar: `padding-top: var(--shell-inset-top, 0px)` |
| `--shell-inset-bottom` | set to the height the tab bar covers, and to `0px` when no bar covers the screen (a page that declares no tabs, a sheet or popover, a wide window, the keyboard up) | pad the bottom of the page |

```css
.shell-native .site-header,
.shell-native nav[data-shell-tabs] { display: none; }
body { padding-bottom: var(--shell-inset-bottom, 0px); }
```

A build of 0.1.2 or earlier kept the last bar's height after the bar went
away, on a page with no tabs and in a sheet. A browser never sets the
variable, so the fallback in `var()` applies there.

**When a window is wide.** One measure decides it, for the app's own wide
layout (no tab bar, the toolbar's section switch, native panes) and for the
classes alike:

- On a Mac, every window, at any width.
- On an iPhone, never, at any width. Turned on its side it is wider than
  767 points and keeps its bar.
- On an iPad, a window 768 points and up: where the page's own
  `(max-width: 767px)` stops matching. Narrower, the app draws the phone's
  bar and the page is marked `shell-native`.

So a page that uses that same query for its own layout agrees with the app.
In a browser no class is set and the page's own queries decide alone. A
build of 0.38.2 or earlier laid an iPad window out wide by its size class
instead, so a window of regular width under 768 points (an iPad mini held
upright, half of a large iPad's split) had the app's wide chrome around a
page marked `shell-native` and not `shell-panes`. On an iPhone on its side
those builds marked the page by its width, so a phone wider than 767 points
was not marked `shell-native` while the app drew its bar.

## 3. Declarations

### Tabs

Your own navigation, marked up:

```html
<nav data-shell-tabs>
  <a href="/inbox"    data-shell-tab="inbox"    data-shell-icon="bubble" aria-current="page">Inbox</a>
  <a href="/settings" data-shell-tab="settings" data-shell-icon="gear">Settings</a>
</nav>
```

| Attribute | On | Says |
|---|---|---|
| `data-shell-tabs` | the `<nav>` | this is the tab bar |
| `data-shell-tab="<id>"` | each link | a tab, and its stable id |
| `data-shell-icon="<name>"` | each link | the icon: a name from the app's map, or an SF Symbol's own name |
| `aria-current="page"` or `aria-selected="true"` | one link | the selected tab |
| `data-shell-root` | a tab link | the page that is the tab's root |
| `data-shell-section`, `data-shell-section-icon`, `data-shell-place`, `data-shell-label` | a tab link | how a wide window and a phone word the tab |
| `data-shell-account` | a tab link | this tab is the person, not a section: a wide window draws it apart, at the toolbar's trailing edge, worded by its `data-shell-label` |

An icon name is looked up in the app's map first (`bubble`, `gear`, `grid`
and the rest in `ShellIconMap`), so the names that worked before keep their
glyph. A name the map does not know is used as the name of an SF Symbol
(`folder`, `person.2`) when the system has one by that name. Anything else is
drawn as a circle. The same rule applies wherever the app draws an icon the
page named: `data-shell-section-icon` and the header's toolbar items. A build
of 0.1.2 or earlier knows only its map and draws a circle for any other name. A
browser ignores the attribute.

One tab alone draws no bar: a bar is for switching, and there is nothing to
switch to. A page with a single section can still declare it as a tab, to
give it a screen to the left (`data-shell-root`, below). A build of 0.5.1 or
earlier draws a bar of one.

`data-shell-tabs="hidden"` keeps the tabs and hides the bar while this page is
on top, as UIKit's `hidesBottomBarWhenPushed` does: a chat, whose composer is
the bottom of a phone. The page pads by nothing (`--shell-inset-bottom` is 0),
and going back to a page without it brings the bar back. A push still
loading keeps the bar of the page beneath until it speaks. Prefer it to
leaving the tabs out: a page with no tabs also loses a wide window's section
switch and, as a tab's root, ends the other tabs' stacks. Any other value is
the bar as usual. A browser ignores the value; a build of 0.15.0 or earlier
shows the bar.

A tab with `data-shell-root` has two pages: its `href` is the list you
switch among, and its root is what the tab opens. On a phone the list is the
screen to the left of the tab's root: a swipe in from the leading edge, or
the button the bar wears where a back arrow would stand (named by
`data-shell-section`, drawn as `data-shell-section-icon`), pulls it in. A
link in it that says `push`, or goes deeper than the list's own page
(below, "Links with no word"), opens in the main screen and the list slides
away; a `sheet` link in it rises over the main screen. Any other link loads
in the list itself, as in a browser. Only the root has it: a
pushed screen's edge swipe goes back. A wide window has no such screen; its
sidebar is the page's own.

The list stays loaded and connected once it has been pulled in: slid away,
it stays in the window, just past the edge, so its page keeps
`document.visibilityState` at `visible` and iOS, short of memory, ends other
pages before it. It is the screen a person goes back to most; it comes back
as it was left. A build of 0.35.4 or earlier took it out of the window,
where iOS ended it first and it came back white, loading again.

Each tab is its own navigation stack. Tapping a native tab shows that tab's
stack and loads the link's `href` the first time. The label is the link's text.
Render the same `<nav>` on every page, with the same ids.

Which tabs there are is the document's to say, and it may say it per person: a
tab only some people are let into is a link only they are sent. The app has no
list of its own, so a tab is added or taken away with no build of it. A phone's
tabs share its width once they would not fit at their own size. A build from
before 0.1.2 does not, and more than three tabs run off a phone's edge there.

On a phone the bar folds to the lit tab, at the leading edge, while a person
scrolls down, and unfolds when they scroll back up or tap it. What scrolls may
be the document or a part of it that scrolls in its place (a column inside a
fixed frame), as long as that part is at least half the window tall. A build
of 0.5.0 or earlier follows the document only.

### How a navigation is presented

Three places can say it. The first that speaks wins.

1. The link, as it is tapped: `<a href="/billing" data-shell="sheet">`
2. The response, before it renders: `X-Shell-Present: sheet`. It is read
   only for `sheet`, `popover` and `external`, and only on a screen of a
   tab's stack (or a pane) that already shows a page, with no sheet or
   popover up. Anywhere else (a screen's first page, a page in a sheet or
   popover) and for any other value, the page loads where it was going.
3. The page: `<meta name="shell:present" content="sheet">`, or
   `data-shell-present="sheet"` on an element, for a page that arrived without
   an HTTP response. It never opens a presentation: it keeps a sheet's or a
   popover's flow going, and marks a landing `push` (below).

| Value | The app |
|---|---|
| `push` | pushes a new screen onto the tab's stack |
| `sheet` | opens a sheet with a stack of its own |
| `popover` | opens a popover over the screen. On a phone it is drawn as a sheet, except one the bar's title opened (below). |
| `window` | a page that stands for something of its own (a permalink, a log to watch): a window of its own where the app opens windows (a Mac, `configuration.openWindow`), a sheet anywhere else. The window opens as that page alone (below, "A window for one page"). |
| `dismiss` | closes whatever is on top (a popover, a sheet, or the pushed screen). With nothing to close, the link loads as a plain link. |
| `external` | hands the URL to the system (Safari, another app) |
| `root` | reserved. Today it loads in place. |
| `inline` or nothing | loads in place, as a browser would |

An unknown value on a page is the same as nothing said. On a link it loads in
place, as `inline` does: a link with any `data-shell` value is never pushed
for going deeper (below, "Links with no word").

A web popover can have a page of its own. The button that opens it says how
the app shows that page and where it is:

```html
<button popovertarget="accounts" data-shell="popover" data-shell-href="/agents/9/account">Accounts</button>
<div id="accounts" popover>…the same choices, for a browser…</div>
```

A browser opens the web's popover. The app opens `/agents/9/account` as its
own popover (or `sheet`), and the web's stays shut.

`data-shell-under="<url>"` on a `push` link names the screen that belongs
beneath it, so back from a deep link goes up, not to wherever the person came
from.

Every page of a flow shown in a sheet declares `sheet`. A page that does not is
taken as the flow's landing: the sheet closes and the screen beneath loads it.

**A sheet as tall as its page.** A short page in a sheet (a list of three
ways to attach a file, a picker of a few choices) can ask for a sheet only as
tall as itself rather than the full one:

```html
<meta name="shell:sheet" content="fit">
```

or `data-shell-sheet="fit"` on an element, for a page reached without an HTTP
response (a LiveView live redirect keeps the `<head>` it was served with, so
the app drops a `shell:sheet` meta there as it drops `shell:present`).

| Value | The sheet |
|---|---|
| `fit` | stands as tall as the page's body (its margins included), plus the sheet's own bar above it and the room for the home indicator below it, with the drag indicator on top. It follows the page as it grows or shrinks (a progress row appearing), by any means: a node added, a class changed, a picture loaded. A page taller than the full sheet gets the full sheet and scrolls in it. |
| anything else, or nothing | the full sheet, as before |

The sheet is sized from what its page reports: until the page has reported it
is the full sheet, and it settles to the page's height once it has, in one
move. It changes height only while it stands still: not while it is still
rising, not while the keyboard comes or goes (a link tapped from a field
that has the keyboard up), not while it closes. A page that reports in the
middle of any of those gets its height when the movement is over. A warm
page (`data-shell-warm`) has reported before the tap, so its sheet opens at
its height at once (from the second sheet the app shows: the first is where
the app measures the sheet's bar). A build of 0.15.0 to 0.17.0 resized the
sheet as soon as the page reported, even mid-rise over a leaving keyboard,
where the sheet could stand the whole screen tall with its page at the top;
a page opened from a field with the keyboard up is safest without `fit`
there.
The page decides its height from its content alone: a body sized by the
window (`min-height: 100vh`, `height: 100%`) is as tall as the sheet it is in,
and fits nothing. Each page of a flow speaks for itself: going on in the sheet
to a page that does not say `fit` makes the sheet full again. The person can
still drag the sheet down to close it, as any sheet.

On an iPad a fit sheet in a wide window is a form in the middle of the window
as tall as its page. On a Mac it is as tall as its page, at the sheet's usual
width, up to the window's height less a margin. A popover drawn as a sheet on
a phone is not sized by it.
A browser ignores the meta and the attribute. A build of 0.14.0 or earlier
shows the full sheet.

A landing that declares `push` (`<meta name="shell:present" content="push">`,
or `data-shell-present="push"` for a page reached without an HTTP response)
is pushed over the screen beneath instead, which keeps its page, so back from
the new record goes to the list the flow was opened from. The landing is read
the way every page of the flow is, from the page's own declaration. A link
inside the sheet cannot say it, because `data-shell="push"` there already means
the flow's next page, and an `X-Shell-Present` header on the landing's response
is not read for it. A build of 0.1.2 or earlier loads a `push` landing in
place, as it loads every landing. A browser ignores the declaration.

A `push` landing is pushed only when it lies beneath the page of the screen
beneath, by the same rule as a link with no word (`/agents` to `/agents/9`).
A landing beside that page (`/agents/9` to `/agents/2`) loads in its place,
so choosing another record from a sheet or popover never grows the stack. A
build of 0.2.0 pushes every `push` landing.

A popover's flow lands the same way once one of its pages has declared
`popover`: a link inside it to a page that does not is the landing, and the
popover closes at once while the screen beneath shows it, by the rules above.
A popover whose pages never declare `popover` keeps loading its links inside,
as before. A build of 0.2.0 or earlier keeps every popover's links inside.

From the moment a popover whose flow lands starts going to another page (a new
document, or a LiveView navigation, its `phx:page-loading-start` of kind
`redirect`) until that page reports, the popover's page is hidden: the page
could be the landing, and the landing never paints inside the popover. A page
that stays shows; a landing closes the popover without having shown. The
landing is loaded twice, once by the popover, which finds out what it is,
and once by the screen beneath. A build of 0.2.0 or earlier shows the landing
in the popover for a few frames before it closes.

A landing that a screen lower in the same stack already shows is a way back
to it: the app pops to that screen instead of loading the page over the top
one. From an agent pushed over Home, the switcher's link to Home goes back to
Home, not to Home with a back arrow to Home. One address is the same origin,
path (a trailing slash aside) and query; the fragment does not count. The
screen comes back as it does after a back tap: a LiveView page reconnects and
renders afresh, and nothing reloads it. Whatever the landing declares, the
pop wins. A build of 0.2.0 or earlier loads every landing by the rules above.
A browser has no stack and follows the link.

**Pictures and files to look at.** Nothing is declared. A picture is an
`<img>`, and a file is a link to one:

```html
<img src="/photos/42-small.jpg" srcset="/photos/42-small.jpg 480w, /photos/42.jpg 2400w"
     sizes="160px" alt="The harbour at dawn">
<a href="/files/report.pdf">The report</a>
```

In the app, tapping an `<img>` that is not inside a link or a button opens the
system's viewer on it: links go somewhere, pictures open. A picture that is
decoration says so as HTML does, `alt=""` or `role="presentation"` (or
`"none"`), and opens nothing; so does one whose tap the page handles itself
and says so with `preventDefault()`. Every picture of the page that would
open is in the row, in the page's order, opened at the one tapped (the forty
nearest it, when there are more). Each one's file is the largest candidate of
its `srcset` (the widest `w`, else the densest `x`), else its `src`.

The viewer opens the moment the picture is tapped, on the picture's own
bytes as the page loaded them (read back from WebKit's cache, so whole and
with no request; if they do not come at once, a snapshot of what is on the
screen). When those are the file (no larger candidate) there is nothing more
to fetch. Otherwise the file is fetched with the page's session and takes
their place when it is in, at the same place and zoom, while a small ring in
the viewer's corner fills as it comes (a Mac's panel says it in its title);
if it does not come, the picture stays and the viewer says so. Nothing is
drawn over the page. Closing the viewer, from its first frame, stops the
file. One look is open at a time: a tap while one opens or is open opens
nothing more (on a Mac, a click on another picture shows that one in the
panel instead).

A link of the page's own origin is a file to look at when its response says
it is a picture or a PDF (`Content-Type: image/*` or `application/pdf`). The
app asks as the finger comes down, with a `HEAD` (or, if the server refuses
`HEAD` with a 405 or 501, the first byte of a `GET`) carrying the page's
session, so the answer is usually in before the finger lifts. Such a link
opens the viewer at once and the file comes in behind it; a PDF goes to Quick
Look once it is in. Any other link goes on as a link. A link whose answer has
not come waits for it, never more than 300 ms, and then goes on as a link. A
link with `data-shell` saying `push`, `sheet`, `popover`, `window`,
`dismiss` or `external`, a LiveView link (`data-phx-link`), one with
`download` or `target`, and a `#hash` on this page are not asked. Every
other same-origin link is: one with no word (a deeper one too), `inline`,
`root` or an unknown value. A file of another origin
is not fetched, and a picture of another origin does not open.

On an iPhone or iPad the viewer opens out of the picture and a flick down
sends it back there; anything else, Quick Look; on a Mac, Quick Look's
panel, from which Esc or its close button closes it. A browser has no viewer:
its pictures stay pictures and its links links.

From 0.38.15, opening a picture in a new Mac Quick Look panel centers it
on the page’s display at 85% of the available width and height. The panel
keeps its size as the original replaces a thumbnail and as you move between
pictures. Older Mac apps leave the initial size to Quick Look. The browser
and phone viewers are unchanged.

From 0.38.14 a Mac page can call `window.shellPreview(file)` from a click
to open a local JavaScript File in Quick Look, including before upload.
It returns true when handed off. Keep the page fallback if the function
is absent (older apps, iOS, browsers) or returns false. WebKit reads the
page's own blob URL into the viewer's temporary folder. The file stays
local. For downloads the viewer uses the response length when WebKit
does not provide a total. Unknown lengths remain indeterminate.

This replaced `data-shell="preview"` (0.36.4). A build of 0.36.3 or earlier
opens a viewer only for a link that says `preview`; 0.36.4 reads that value
as any other link, which is a file to look at if its response says so.

**Press and hold.** On an iPhone or iPad, a link that says `push`, `sheet`
or `popover` can be pressed and held: the system's preview rises with the
page the link goes to, loaded in a screen of its own. Tapping the preview
opens the link as it says, in that same screen, so nothing loads twice;
letting go drops it. Under the preview is a short menu: Open, which does
what tapping the preview does, and, for a link that stands for a file, Share:

```html
<a href="/photos/42" data-shell="sheet" data-shell-share="/files/42.jpg">…</a>
```

`data-shell-share` names a file of the app's own origin (a picture, a
document). Share fetches it with the page's session, as a link that says
`download` is fetched, and hands it to the system's share sheet. A file of
another origin is not offered. There is nothing else to add to the link. A link that does
not say how it opens is not held at all, and neither is one the app would
send to a browser or hand to an interceptor, nor one that says `window`: a
build of 0.38.3 or earlier gave a `window` link the system's callout with no
preview in it. To keep one declared link from
being held, give it `-webkit-touch-callout: none` in your own CSS with
`!important`. A build of 0.9.0 or earlier previews nothing, and one of
0.10.0 previews with no menu; a browser shows its own menu for the link.

**Keeping a destination ready.** `data-shell-warm` on a link that says
`popover` or `sheet` asks the app to have that page ready before the tap:

```html
<a href="/agents" data-shell="popover" data-shell-warm>Switch agent</a>
```

While a page on the stack carries such a link, the app keeps a screen for its
URL loaded and connected (its LiveView socket stays up, so it is current when
shown). Tapping the link shows that screen at once instead of loading one.

- One screen per URL, shared by every page that asks for it.
- At most two are kept, the top screen's first.
- When no page on the stack asks for it any more, it is let go.
- After it closes it is kept ready for next time, loaded back at its own URL
  if the person went elsewhere inside it. That happens once it has finished
  going away, off screen, so it does not redraw as it closes; opened again
  before then, it goes back at once.
- Until it is shown it is not the top screen: the bar, the theme colour and
  the tabs never read it, and a link or redirect inside it never opens a
  browser or a presentation.
- Same origin only.

The page in the warm screen should declare its own presentation
(`<meta name="shell:present" content="popover">`), as every page of a sheet
flow does, so that a link inside it to a page that does not is that flow's
landing.

A build of 0.2.0 or earlier ignores the attribute and loads the page when the
link is tapped. A browser ignores it too. A page that also wants a browser to
fetch ahead can add the web's own `<link rel="prefetch" href="/agents">`, which
the app does not read: a prefetch hint is a fetch, and this is a live screen.

**Links with no word.** At every width, a same-origin link that goes deeper
than the current path pushes without being told: its path has more segments
than this page's and lies under this page's parent (`/threads` to
`/threads/7`). On a wide window, one to the same path as a sidebar row, or a
LiveView patch, loads in place instead (below, "The page's sidebar"). A link
with any `data-shell` value, one that names a method, one to a file
(`download`), another window (`target`), another origin or a `#hash`, and one
inside `[data-shell-chrome]`, `[data-shell-tabs]` or a `[data-shell-item]`
never does. Say `data-shell="inline"` on a deeper link that should load in
place.

A link names a method with `data-method` or with any attribute of the form
`data-*-method` (`data-turbo-method`, say). It is a script's word for a link
that is not a `GET`, and a pushed screen would load it with a `GET`, so the
app leaves the click to the page. The app reads the name, not the value. A
browser ignores these attributes unless a script of the page reads them. A
build of 0.38.2 or earlier reads only `data-method`, and pushes a deeper link
with any other method attribute; give such a link `data-shell="inline"` for
those builds.

As with a link that says `push`, the app starts loading a deeper link as the
finger comes down, so the screen that slides in has something to show; a
build of 0.38.3 or earlier gave that head start only to a link that says
`push`. A browser does neither.

**A file to keep.** A same-origin link that says `download` is fetched by
the app with the page's own session and handed to the system: the share
sheet on iOS (Save Image, Save to Files, AirDrop), a save panel on a Mac. The
file is named by the attribute's value, with the type's own ending added
when it has none (`download="chart"` on a PNG is `chart.png`). Nothing else
is needed from the page; a browser downloads the same link. For Save Image to
work the app's Info.plist must carry `NSPhotoLibraryAddUsageDescription`. A
build of 0.8.0 or earlier does nothing when such a link is tapped.

**A file to send.** A page's file input (`<input type="file">`) opens the
system's own picker, as in a browser: on iOS, WebKit's menu of the photo
library, the camera and Files; on a Mac, the Open panel, as a sheet on the
window, choosing several files when the input says `multiple`. Nothing is
needed from the page. A Mac build of 0.12.3 or earlier opened nothing when
one was clicked.

The app's Info.plist must carry `NSCameraUsageDescription`, and
`NSMicrophoneUsageDescription` for a video with sound: iOS's menu offers the
camera for any file input, and iOS ends an app that reaches the camera without
them, every time, with no message (a TCC privacy violation in the crash
report). A page with a file input is enough to need them.

**A new window.** A same-origin link with `target="_blank"` (or any target
that names a new window), and a same-origin `window.open`, open as a new
screen pushed over this one, as a browser opens a new tab over the page you
were on. Inside a sheet's flow it loads in the sheet, as a pushed link does
there. Another origin goes outside, as every cross-origin link does. A build
of 0.1.2 or earlier loaded it over the current screen instead. A browser opens
a new tab, as always.

**A window for one page.** A link that says `data-shell="window"` opens its
page in a new window of the app where the app opens windows, a sheet where it
does not (a phone, an iPad). Give it `target="_blank"` too and a browser
opens it in a tab of its own, as the web does:

```html
<a href="/runs/7/log" data-shell="window" target="_blank">Watch it</a>
```

That window is a **page window**: a sheet that is a window (0.38.0). The app
is told what kind of window to open, and the window lives by its kind's rules
from before its first page loads; nothing is worked out later from what a page
says.

- It has no sidebar and no tabs, whatever a page loaded in it declares, and
  nothing about it is remembered for the next launch.
- `dismiss` with nothing over its page closes the window. A page that is
  finished says so that way, and never by going somewhere else.
- Its pages declare the flow as a sheet's pages do
  (`data-shell-present="sheet"`), which is also what makes the same pages a
  sheet on a phone or an iPad. Once one has, a page that does not is the
  landing: the window closes and the window that opened it shows the landing,
  by the rules a sheet's landing follows. A push inside the flow is its next
  page and loads in place.
- A page window whose pages never declare a flow keeps loading its links
  inside, and a push pushes.

A build of 0.36.5 to 0.37.0 opened such a window as a copy of the main one
that left out the remembered sidebar: a page in it that declared a sidebar
split the window, `dismiss` loaded its link, and a page that went elsewhere
turned it into another main window. A build of 0.36.4 or earlier also opened
it split from the remembered sidebar.

A same-origin link clicked with Command held (or the middle button) opens in a
new window of the app, when the app opens windows
(`configuration.openWindow`). That is the web's own convention, so there is
no attribute for it. With no such hook, and in a build of 0.1.2 or earlier,
it opens as a plain click would. A browser opens a new tab or window. A click
with Shift, Option or Control held is not read for a declaration either: the
web view takes it as it is.

### The page's header

The app draws the bar. The page says what goes in it.

| Declaration | Says |
|---|---|
| `<meta name="shell:title" content="...">` | the document's title. Falls back to `<title>`. A wide window's bar says it (below); a phone's says it when the page's header has no title. |
| `data-shell-heading` | the page's large heading; with none, the first `<h1>` drawn larger than 8 by 8 pixels. While it is on screen and its words are the bar's title (case aside), the bar's title stays blank, and it fills in as the heading scrolls away. A heading with other words leaves the title alone. |
| `data-shell-mark` | inside that header (below): a picture beside the bar's title |
| `data-shell-chrome="header"` | your own header. The app hides nothing: hide it in your CSS under `.shell-toolbar` (section 2). |
| `data-shell-title` | inside that header: the title element. Its text is the bar's title on a phone, and in an iPad's sheet or popover. A value on the header element itself (`<header data-shell-chrome="header" data-shell-title="Harbor">`) wins over it. |
| `data-shell-subtitle` | inside that header: the line under the title, drawn under it on a phone |
| `data-shell-item="<role>"`, `data-shell-label` | inside that header: a control the app draws as a toolbar button. A tap clicks your control. Its words are its `data-shell-label`, else its `aria-label`, else its text. |
| `data-shell-item="back"` | the way back. A phone's screen that is not pushed draws it at the bar's leading edge, unless the screen has a list to its left. A pushed screen has the platform's own ‹ instead, and a wide window draws neither. |
| `data-shell-item="close"` | the page's own way out of a sheet or popover. It, or any item with `data-shell-icon="close"`, takes the place of the app's ✕. |
| `data-shell-item="action"` | with a `data-shell-icon`: drawn as the icon alone; its words are its accessible name, and a Mac's tooltip |
| `data-shell-item="account"` | you. Not drawn on a wide window, nor on a phone whose tabs have an account tab; elsewhere drawn as its words. Its words also name you at a wide window's trailing edge when the account tab has no `data-shell-label`. |
| `data-shell-toolbar="only"` | on such a control: draw it in a wide window's toolbar alone, never a phone's bar. Every window draws every other item the page declares: the app's bar is the page's header, on every platform and at every width (0.36.0; a build of 0.35 or earlier drew on a wide window only the items marked `data-shell-toolbar`, and left the page to keep its own header there). |
| `data-shell-item="inspector"` | anywhere in the page: the show/hide of the page's trailing column (an inspector, a detail column). A wide window draws it at the toolbar's trailing edge and a tap clicks the element, as `data-shell-item="sidebar"` does for the sidebar at the leading edge. A phone's bar does not draw it. |
| `data-shell-chrome="<part>"` | any other web chrome the app replaces (`masthead`, `sidebar-toggle`) |

A tap on a native toolbar button clicks the real element in the page. The
server decides what a button does by what that element is.

Which title the bar says depends on where it stands. A phone's bar, and an
iPad's sheet or popover, say the header's title, else the document's. A wide
window's bar says the document's (`shell:title`, else `<title>`), trimmed
against the header's title: `Memory: Harbor` under a header titled `Harbor`
says `Memory`, and `Harbor: Memory` says `Harbor`. A document with no title
says the header's.

A sheet on a phone always has a ✕ unless its page declares its own close. Alone
it stands at the bar's trailing edge. When the page puts an item of its own in
the bar (Share, Save), the ✕ moves to the leading edge and the item keeps the
trailing one, so the way out is never beside the action. A build of 0.12.4 or
earlier drew the ✕ beside the item.

### Where the title leads

The bar's title can lead somewhere, two ways.

A title that is a link, or holds one, makes the bar's title a button. A tap
clicks your link, so the link's own `data-shell` says how it opens. A title
whose link says `sheet` or `popover` wears a small chevron beside it, as a
title menu does; a build of 0.2.0 or earlier draws none:

```html
<header data-shell-chrome="header">
  <a href="/agents" data-shell="sheet" data-shell-title>Ada</a>
</header>
```

A `<nav data-shell-menu>` anywhere in the page makes the bar's title open a
native pull-down menu built from it. The menu is read with every state the
page reports, so it is in memory before the tap and opens with no load, and
it follows the page as LiveView patches the nav.

```html
<nav data-shell-menu>
  <a href="/agents/new" data-shell="sheet" data-shell-icon="plus">New agent</a>
  <div role="group" aria-label="Agents">
    <a href="/agents/1" data-shell="inline" aria-current="page">
      <span data-shell-title>Ada</span> <span data-shell-subtitle>Working</span>
    </a>
    <a href="/agents/2" data-shell="inline">
      <span data-shell-title>Grace</span> <span data-shell-subtitle>Idle</span>
    </a>
  </div>
</nav>
```

| In the nav | Says |
|---|---|
| `a[href]` | an item. Its words are its `data-shell-label`, else its `data-shell-title` element's text, else its own text (its `data-shell-subtitle` left out). |
| `role="group"` with `aria-label` | a section of the menu, headed by the label. Sections stand in the order of their first link; links outside any group are one section with no heading, in the same order. |
| `data-shell-subtitle` inside a link | the item's second line |
| `data-shell-icon` on a link | the item's icon, by the same rule as a tab's |
| `aria-current` on a link (any value but `false`) | the page in view, drawn with a checkmark |

A title link that says `data-shell="popover"` opens its popover under the
title, and it stays a popover on a phone too rather than becoming a sheet.
It has no bar of its own, it is up to 360 points wide, and it is as tall as
its page's body, up to 60% of the window. With `data-shell-warm` it shows at
once; that is the switcher:

```html
<header data-shell-chrome="header">
  <a href="/agents" data-shell="popover" data-shell-warm data-shell-title>Ada</a>
</header>
```

Any other popover keeps its form: a sheet on a phone, a popover over the
window elsewhere. A build of 0.2.0 or earlier draws a title popover the same
way as any other.

Choosing an item clicks your link; choosing the one marked current does
nothing. `data-shell="inline"` replaces the
current screen's page in place, so the stack does not grow: back from it
still goes to the screen beneath, not through every item visited. With the
menu and a title link both present, the menu wins.

A browser shows the nav as the links it is. A build of 0.1.2 or earlier draws
the title as words and ignores the nav, which stays whatever the page makes
it; give the same links a place in the page (a sidebar, a list) so an old app
can reach them.

A build of 0.1.2 or earlier reads the title only from a value on the header
element, and the title and line only from the legacy `data-scope-name` and
`data-scope-sub` elements. A header that marks its title and line only with
`data-shell-title` and `data-shell-subtitle` elements has an empty title and
no line in such an app's bar on a phone; say the title as a value on the
header too if old builds matter. A browser ignores all of these.

### The page's sidebar

```html
<aside data-shell-sidebar>
  <a href="/threads/7">Thread 7</a>
  <a href="/threads/8">Thread 8</a>
</aside>
```

`data-shell-sidebar` on an element says it is the page's own sidebar, the list
a wide window shows beside the detail. On a wide window (section 2: an iPad
page 768px and up, and on a Mac at any width) a link
to the same path as one of the sidebar's links loads in place, even when it is
declared `push` or is deeper than the current page: picking a row switches the
detail beside the list rather than pushing a screen. A phone is unchanged:
there the sidebar's links push as any other link does.

**Where a wide window's title stands.** With a section switch in the middle of
the bar, the title leads: it stands at the leading edge, over the column it
names. With no switch the title has the middle, as a window's title does, with
the page's `data-shell-subtitle` under it. The bar draws it, always: nothing is
measured against the page's columns. (0.30 to 0.35 let a Mac's page draw its
own title under the bar, `data-shell-title-drawn`; 0.36.0 reads it no more.)

The element with id `facet-rail` is read the same way and always will be; it
is the name the first app's pages used before the attribute existed. A build of
0.1.2 or earlier reads only that id, so on an old app a sidebar marked only with
the attribute pushes its links on a wide window. A browser ignores the
attribute.

### Panes: columns that are pages of their own

```html
<aside data-shell-sidebar data-shell-pane="/threads">…</aside>
<main>…</main>
<aside data-shell-inspector data-shell-pane="/threads/7/details">…</aside>
```

`data-shell-pane` on the page's sidebar or its trailing column says that column
is also a page of its own, at that address (absolute, or relative to the
origin). It must be of the app's origin and an address the app would load as a
tap would: one an interceptor of the app takes is never loaded as a pane. A wide window (a Mac, an iPad at
full width) then draws it natively: the platform's split view, with the
sidebar as a column a person can drag wider or narrower and fold away, and the
trailing column as the platform's inspector, with its own show and hide. Each
pane is a web view of its own, with its own connection. The main page hides its
own copy of the column from its first frame (`html.shell-panes`, below). A
phone, and a browser, are unchanged: the page lays the columns out itself, as it
always has.

**Panes are a leaky abstraction, and you pay for them in your templates.**
Everywhere else in this protocol a page is one document and the app works out
the rest. Panes are the exception: to get a native sidebar you have to be able
to render the sidebar on its own, apart from the page beside it, and the same
goes for the inspector. A sidebar that lives inside your layout and reads the
page's own data (the record in view, the user's filters) has to be pulled out
into something that can stand at its own address and learn what it needs some
other way: from the session, from its own queries, or from the main pane over
the bus (below). Think about this when you lay out your server-side views:
for each column, ask whether it can render without the page it stands beside.
If it can't, it isn't ready to be a pane. It is a real price. It buys a window
that resizes, folds and looks like the platform's own, and that is worth
paying for.

There are two ways to pay it:

- **Its own page (the efficient way).** Give the column an address that renders
  that column and nothing else: `data-shell-pane="/threads"`. The sidebar then
  stays loaded while the main pane moves, and nothing is drawn twice.
- **The same page, shown in part (the easy way).** `data-shell-pane` with no
  value means the same address as the page. The pane loads the whole page again
  and shows only that column, pinned to fill the pane. Nothing in your templates
  has to move, but the server draws the whole page once per pane, every script
  on it runs once per pane, and a sidebar shown this way loads again each time
  the main pane goes somewhere else. It suits a trailing column that follows
  the page anyway; it is a poor sidebar.

**Where a pane's links go.** A link in the sidebar that says `push`, or goes
deeper than the sidebar's own page (above, "Links with no word"), opens in the
main pane, in place (a live navigation where the page is LiveView, a load
where it is not). So does a row: a link with no word to the same path as a
link in the pane page's own `[data-shell-sidebar]` (or `#facet-rail`), a
LiveView patch included, at any width. That is what makes the same page shown
in part work as a sidebar: its rows are siblings of the page, not deeper, and
without this they would load in the pane. A `sheet`, `popover`, `window` or
`external` link opens as it says. Any other link (one with no word that is
neither deeper nor a row, `inline`, `root`) loads in the sidebar's own pane.
Say `data-shell="inline"` on a row that should stay in the pane. A build of
0.38.3 or earlier loads a row with no word in the pane when it is not deeper,
and on a Mac even when it is, so a same-page sidebar's rows stayed in the pane
there. A browser and a phone, where the page is not a pane, are unchanged. A
link in the inspector opens as it would from the main
pane: a `push` or a link deeper than the inspector's own page pushes onto the
main pane; any other link loads in the inspector. The inspector follows the main pane: when the main pane's page names a
different `data-shell-pane` for its trailing column, the inspector goes there,
and when it names none, the inspector closes.

**What a pane's page is told.** The document in a pane is marked
`shell-pane` and `shell-pane-sidebar` or `shell-pane-inspector` on its
`<html>`, not `shell-native` or `shell-toolbar`: the window's toolbar is over
the pane and the split draws its edges. Those marks come with the app's
answer to the page's first report; until then the page is marked as any
page is from its first byte (section 2), so `shell-toolbar`, and on an iPad,
whose panes are narrower than 768px, `shell-native`. `--shell-inset-top` is
the height of the toolbar over the pane, where the main page's is 0.

**A sidebar's own buttons.** A sidebar pane's page declares items in its
header as any page does (`data-shell-item`, "The page's header" above), and
the app draws them in the part of the toolbar that stands over the sidebar's
column: where a Mac's and an iPad's own apps keep the button that makes a new
one of what the sidebar lists. A tap clicks the pane's own control, so a link
there opens as it says (`data-shell="sheet"`, a row for the main pane).

```html
<header data-shell-chrome="header">
  <a href="/threads/new" data-shell="sheet" data-shell-item="add" data-shell-icon="plus" data-shell-label="New thread">New thread</a>
</header>
```

The pane's `<html>` is marked `shell-pane-items` when the app draws them, so
the page hides its own copy and no button is there twice (0.37.0):
`html.shell-pane-items [data-shell-chrome="header"] { display: none; }`, or
hide a button elsewhere in the page that does the same thing. The sidebar's
show and hide is the split's, and a pane has no way back, so `sidebar`,
`inspector` and `back` there are not drawn. An inspector pane's items are not
drawn. A build of 0.36.6 or earlier draws none of a pane's items and sets no
mark, so the page's own button stays; a browser and a phone, where the page is
not a pane, are unchanged.

**The sidebar's material.** A sidebar pane stands on the platform's sidebar
material: make its page's background transparent
(`html.shell-pane-sidebar body { background: transparent }`) and the material
shows through.

**Columns give way to the page between them.** On a Mac the page between the
columns is never narrower than 400 points: a window narrowed past its columns
and that puts the inspector away first, then folds the sidebar, as the
platform's own apps do, and brings them back in turn as it widens. On an iPad
the sidebar stays beside the page at every width the system splits the window
at (a portrait iPad included), and the page is as wide as the split leaves it,
laid out at that width (under 768 points, as a phone's); only an inspector
opened beside them is put away, or folds the sidebar while it is open. What a
person folded or closed stays so; a column a person opens where it does not
fit is kept, and the other gives way.

**A page on its way is never a blank.** A screen whose page has not drawn
anything yet (one just pushed or presented, or a tab gone to for the first
time), and a sheet or popover hiding its
page while the next one comes, shows nothing for 0.7 s, then the platform's
indicator, and after 6 s a line saying it is still loading. Nothing to
declare; it goes the moment the page draws or fails (and a failure shows the
offline card as before).

**What stands behind a pane.** Each pane is painted behind with its own page's
background, as WebKit reads it from the page, so a column resized faster than
its page redraws shows the page's colour at its edge. Nothing to declare: give
the pane's page a background of its own (a sidebar meant to show the platform's
material keeps a transparent one, and its column is painted with nothing).

**Before the root has answered.** The app remembers the sidebar the last root
of this server declared and opens split at launch, before the page says. A
window opened for one page by a `window` link does neither: it waits for its
page, and its page is not remembered.
A root that does not answer (no server, no network) gets no split, and a root
that declares no sidebar clears what was remembered. A pane whose column the
main page no longer declares is closed, with its connection.

**What the main page is told.** `shell-panes` is on the `<html>` of every page
in a wide window, from the first byte (on a Mac, every page at any width, so a
window widened fast never shows the copy for a frame). Hide the copies:

```css
html.shell-panes [data-shell-pane] { display: none; }
```

**The sidebar's toggle and the inspector's.** In a split the toolbar has the
platform's own sidebar button, so a `data-shell-item="sidebar"` the page
declares is not drawn. A `data-shell-item="inspector"` is still drawn, and opens
and closes the inspector pane instead of clicking the page's element. A page
with an inspector pane and no such item gets a button anyway.

A build of 0.30 or earlier ignores `data-shell-pane` and lays the page out as a
browser does.

### The bus between panes

The panes of a window talk to each other on the device, without the server:

```js
// From any pane, to "main", "sidebar", "inspector" or "*" (every other):
shellBus.post("main", "files", {row: "r7", files: [file]})

// In the pane it is sent to:
addEventListener("shell:message", e => {
  const {from, name, detail} = e.detail // from: "main", "sidebar", "inspector", "sheet" or "shell"
})
```

`detail` is anything JSON can carry, and files: a `File`, a `Blob` or a
`FileList` anywhere in it arrives as a `File` again, with its name and type
(read into memory and copied, so keep it to what a person drops, not gigabytes:
`post` refuses files over 32 MB in all, its promise rejected with a
`RangeError`). A message goes to the panes of the window it was posted in,
never further, and is gone if no pane is listening.

Who may speak, and who hears: only a screen standing in the window posts, the
main screen (the top of its stack), a pane, or a sheet or popover over them (as
`"sheet"`). A screen under a push, one kept from before, one loading off
screen, or another account's says nothing. A pane hears a message only while
its page is of the app's origin: one that has gone elsewhere hears nothing.

So a page has two buses. The server's (LiveView, PubSub, or whatever your
framework pushes over) is for anything that is true: what is selected, what
changed, counts. This one is for what happens in a moment on one device: a file
dropped on a row of the sidebar, handed to the main pane's form. Use either, or
both: a pane can hear something on this bus and tell its server, which tells
every pane that cares.

**What the app says on it.** The app posts `"main"` from `"shell"` to the
sidebar and the inspector, `{url}`, whenever the main pane's page changes, and
to a pane that has just loaded. On a phone the drawer (the screen to the
left) is the sidebar and is told the same, so it can light the page open.
From 0.38.12 the open drawer also paints its background to the leading
screen edge in landscape. Earlier versions left a dim strip there.
From 0.38.11 the drawer background extends behind the status bar and home
indicator again. Version 0.38.10 clipped both ends of the drawer. This is
a native layout change with no effect in a browser.
From 0.38.10 the drawer content stays inside the horizontal safe edges while sliding. Earlier
builds could show part of a shut drawer in landscape. An iPhone still sets
`shell-native` above 767 points, so hide the inline sidebar there too.
Browsers keep their own layout. `shellBus.last` keeps the last message of each
name, for a listener added after it arrived (a message that carried files is
kept there without its `detail`, so files are not held for good):

```js
const at = shellBus.last.main?.detail.url
```

`shellBus` is on `window` from the document's first script, in every screen
the app shows. A browser has none: check for it.

### A press that is felt

```html
<button type="submit" data-shell-feedback>Send</button>
```

A press on an element with `data-shell-feedback` (or inside one) is felt: on
an iPhone, the system's light tap, as its own controls give; on a Mac, the
trackpad's. `data-shell-feedback="medium"` or `"heavy"` is a firmer tap. A
disabled button gives none. Keep it to the presses that change something,
such as sending; a tap on every control is noise. A build of 0.27.0 or earlier,
and a browser, ignore the attribute.

### The chrome's colour

The native chrome (the tab bar's lit tab, toolbar buttons, a menu's
checkmark) is tinted with the page's CSS `accent-color`, read as computed on
the root element, so it follows the page's own light and dark rules:

```css
:root { accent-color: #0a7d55; }
@media (prefers-color-scheme: dark) { :root { accent-color: #4cc38a; } }
```

There is no attribute: a browser already tints its own form controls with
`accent-color`. A page that sets none, or says `auto`, leaves the app's own
accent colour. A build of 0.1.2 or earlier ignores it and keeps the app's.

Before a page has painted (a launch, a screen still loading) the app paints
its window with the last page's `<meta name="theme-color">`, kept per origin,
its `media` variants included, so a dark page launches dark:

```html
<meta name="theme-color" content="#f5f0e3" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#1c1b19" media="(prefers-color-scheme: dark)">
```

With none seen yet, it is the system background. Once a page has reported,
the window behind it takes the page's own background: the body's computed
`background-color`, else the root element's, else the page's `theme-color`
meta, for a page whose background is transparent. A build of 0.2.0 or earlier
used the system background (black in dark mode) until the first page
painted. A browser reads the same tags for its own chrome. The app's launch
screen, before Hyperkit runs at all, is the app's own.

### The oldest app you still serve

```
X-Shell-Minimum-Build: 12
```

An app whose build is below this shows an update card and does not render the
page. A minimum of 0, or none, serves every build. An app that says build 0
(the default, when it sets none) has not said a build, and is served whatever
the minimum. Leave the header off until you need it.

A browser ignores the header. A build of 0.38.2 or earlier that says build 0
shows the update card for any minimum above 0.

## 4. Sessions

The web views share one cookie store, so a normal cookie session works with no
changes. Sign-in pages are web pages.

If you sign in natively (Sign in with Apple, a system web auth session), end by
loading a URL in the web view that sets the session cookie. Hyperkit has no
opinion on what that URL is.

A server behind HTTP Basic or Digest authentication (a staging site) gets an
answer only if the app sets `configuration.authenticate`, which is asked for
challenges from the app's own origin and nothing else. With none set, and in
a build of 0.1.2 or earlier, WebKit's default handling stands: with no stored
credential the page shows the server's 401. A browser shows its own prompt.

A server known by its key rather than by a certificate authority (a
self-hosted server with a self-signed certificate, whose key's pin the person
was given) is trusted only if the app sets `configuration.trustServer`. It is
asked for the server trust of the app's own origin over https (scheme, host
and port) and nothing else, for every connection a screen's web view makes
there: the document, fetches, WebSockets and downloads. It answers true
(trust it), false (refuse the connection) or nil (the system's evaluation).
With none set, and in an older app, the system judges every certificate, as a
browser does: a self-signed one fails to load. The server says nothing for
this; what the app pins is the app's business.

A person with more than one account (switching is a link into the other
account's pages) says whose pages these are:

```html
<meta name="shell:account" content="team-7">
```

The value is opaque. When a document says a different account from the last
one, the app parks the tabs of the account left, whole, and brings back the
ones of the account switched to. With no meta, the app falls back to the
legacy rule (section 8). A build of 0.1.2 or earlier reads only that rule. A
browser ignores the meta.

## 5. Pages that change without a page load

The page can report the same declarations many times while its text changes.
The app still acknowledges each new document and settles each completed
round trip. Since 0.38.13, identical declarations alone no longer trigger
native layout updates. Older apps may lay out the window again. Browsers
have no native window controls to update.

LiveView, Turbo, Livewire and Inertia all change the URL and the page without
an HTTP navigation, which WebKit's delegate never sees. The injected script
follows these through four window events. LiveView fires them itself. Any other
framework dispatches them from a few lines of JavaScript.

| Window event | `detail` | Tells the app |
|---|---|---|
| `phx:navigate` | `{ href, patch, pop }` | the URL changed in place, and the script reads the page again. `patch: true` means the same page updated; `false` means a new page replaced it, and the `shell:present` and `shell:sheet` metas are dropped (below). `pop: true` for back and forward. Of `detail`, only `patch` is read today: the URL is read from the document. |
| `phx:page-loading-start` | `{ kind }` | a round trip started. Heard from the document's start, so a page whose own scripts begin its first connection before the document ends is heard too. Nothing is drawn for it: a window's first page and a root loading off screen are not shown until the round trip stops (up to their limit, below), and `kind: "redirect"` hides a popover whose flow lands until the next page reports. |
| `phx:page-loading-stop` | none | it finished. The script reads the page again a moment later and reports it, and the screen is not counted as drawn until that report is in: what the page declares once connected (a header item it no longer has) is what is first shown. |
| `phx:shell-action` | `{ name }` | run a native action the app registered under `name` |

The names carry LiveView's `phx:` prefix because that is where they came from.
They are the protocol's names now, whatever the server.

After `phx:navigate` the script re-reads every declaration in the document. It
also re-reads when the DOM changes (child nodes, `aria-current`,
`aria-selected`, `data-shell-tab`), so a page that swaps its content and
updates its markup is followed even with no event.

When a non-patch `phx:navigate` arrives, the script removes
`<meta name="shell:present">` and `<meta name="shell:sheet">`, because those
metas spoke for the page as first served. The new page says its presentation with `data-shell-present` in its
body.

### Screens that are not showing

A screen that is covered, or in a tab that is not selected, is told to let go
of its connection, and to take it back when it shows again:

```js
window.liveSocket && window.liveSocket.disconnect()
window.liveSocket && window.liveSocket.connect()
```

Any object at `window.liveSocket` with those two methods will be called. If
there is none, nothing happens and the page keeps whatever it has open.

These screens are kept connected though they do not show, so that they are
drawn and current the moment they do:

- A destination kept ready (`data-shell-warm`, above).
- The panes of a wide window's split, a column folded away included.

- The screen to the left of a tab's root (the list, on a phone). The app
  loads it as soon as a page declares it and keeps it up after it slides
  away.
- The last few roots a tab has shown. A link followed in the list puts its
  page in the tab's root; the root it replaces stays loaded, and going back
  to its address swaps it in instead of loading it. The oldest is let go
  past `ShellStackModel.keptLimit` (five), and all of them when the system says
  memory is short.
- A root on its way. A page the tab has not shown loads off screen, in the
  frame of the root it will replace, while that root (and the list, on a
  phone) stays in view. It takes the root's place once it has drawn: its
  document has reported and the first connection, if any, has settled.
  From 0.38.10, subresources still loading do not hold the page back. After
  `ShellStackModel.arrivalLimit` (0.9s) it is shown as it stands.
- A window's first page. A lane is not shown until its root's first page
  has drawn, by the same measure and with the same limit, counted from the
  moment the document arrives: the bar, the room it takes from the page and
  the split are made from what the page declares, and are shown settled
  together. The window's own colour stands meanwhile. A page that fails
  shows its failure. From 0.38.10 a split reserves the sidebar's width
  and shows the root as soon as it arrives. A slow sidebar shows progress
  in its own column. Earlier split builds could hold the whole window
  until both pages arrived. From 0.38.10 a fresh screen that receives no
  first report within eight seconds of commit signals a timeout. A late
  report clears that timeout. If a sheet's destination fails, the sheet
  closes to reveal the failure. Earlier builds could keep waiting in both
  cases. A browser shows the page as it loads.

A page needs to do nothing for any of them. It should expect to stay connected
while off screen, and not treat a connection as someone looking.

On an iPad a sheet is titled as a phone's is: by its own header, centred,
not by the document of the page under it.

### Where a launch opens

The app opens where it was left, as a browser reopens its tabs. It keeps the
address of the root of the tab that was showing, and of up to three screens
pushed over it, the top three if there were more. On the next launch it loads
the root and pushes those screens again, the top one asked for first, so back
still goes down through them. A sheet or popover is a flow part way through,
not a place, and is never kept. A root is kept only when its page declares
tabs, so a flow's landing or the sign-in wall is not where a launch opens.
Only addresses of the app's own origin are kept. There is nothing for a server
to declare: the addresses are the ones it served. A build of 0.3.0 or earlier
keeps the root and the one screen on top, and a newer build reads that.

A kept place may be gone by the next launch. When a kept address answers with
an HTTP error (any 4xx or 5xx), or its load fails for a reason other than the
network, the app does not show that error page: a pushed screen is dropped, so
the one beneath shows, and a root falls back to the origin. The failed address
is forgotten, so the next launch does not try it again. When the network is
the problem the place is kept, and the offline screen says so, with Retry. The
origin's own errors are shown as they always are. A page reloaded because the
system ended its process while the app was in the background (after a long
suspension) is treated the same way. A build of 0.3.0 or earlier shows the
error page.

A redirect to another page of the origin is followed, and the new address is
the one kept. When a pushed screen's page turns out to be one a screen lower
in the same stack already shows (a redirect to the root, or a LiveView that
mounts and navigates to the list because its record is gone), the app pops to
that lower screen rather than show it twice, the root pushed over the root.
This holds for every pushed screen, not only a restored one, by the same rule
as a sheet's or popover's landing. A build of 0.3.0 or earlier shows the page
where it landed, over the screens beneath.

### How a screen performs

A page can ask the app to measure how its screen performs and send it the
numbers, so whoever works on the page (a person or an agent) can see where it
drags instead of guessing:

```html
<meta name="shell:probe" content="/perf/reports">
<meta name="shell:probe-heat" content="on">  <!-- optional: draw the hotspots -->
```

While a screen shows such a page, the app counts the frames it draws and, every
ten seconds and when the page goes away, the page posts one JSON report to that
path with `navigator.sendBeacon` (same origin, the page's own cookies, no CSRF
token: accept it without one, and only from people you trust). A path of
another origin is not sent to. The report:

| Key | Says |
|---|---|
| `v` | 1 |
| `url`, `at`, `viewport`, `dpr` | the page, the time, the window in CSS pixels, the device pixel ratio |
| `native.frames` | the app's frames while the screen was on show: `frames`, `fps`, `expectedMs` (the display's frame), `p95Ms`, `maxMs`, `hitches` (frames twice the display's or longer), `hitchMsPerSecond` (time late per second: under 5 is good, over 10 is felt) |
| `native.scrolling` | the same, for frames while the screen's own scroll view moved. An iPhone or iPad only: left out when it did not move, and always on a Mac |
| `native.thermal`, `native.memoryWarnings`, `native.platform` | `nominal` to `critical` (a hot phone slows itself down), memory warnings since the last report, `ios` or `macos` |
| `page.scrolling` | the same frame numbers measured in the page, while anything in it scrolled. A page that scrolls an inner element (a chat's list) moves no native scroll view, so this is where its scrolling shows |
| `dom.nodes`, `dom.images`, `dom.megapixels` | elements on the page; pictures and the pixels they decode to |
| `dom.layers` | elements that make a layer of their own (`backdrop-filter`, `filter`, `position: fixed` or `sticky`, `will-change`): each costs memory and is drawn again when what is under it moves. Up to 20, each labelled by its nearest element with an `id` and its own tag (`div#feed div`), from the page's first 3000 elements |
| `dom.changesPerSecond` | DOM changes a second (added and removed nodes, text, attributes) |
| `hotspots` | the ten costliest parts of the page, each the nearest element with an `id`: its `nodes`, `megapixels`, `changesPerSecond`, `layers`, a `score`, whether it is `onScreen` and its `rect` |
| `oversizedImages` | pictures of more than a megapixel decoded at more than twice the pixels they are shown at, worst first, at most five |

With `shell:probe-heat` set to `on` the page also draws its hotspots over itself,
red as they cost, each labelled with its numbers; take it out when done.

Nothing is measured on a page without `shell:probe`, and the page's frames are
timed only while it scrolls: a frame loop that never stops keeps a phone drawing
and warm. Probes are for whoever works on the pages: an app runs them only in a
Debug build unless it sets `ShellConfiguration.probes = true`, so a TestFlight
or App Store build sends nothing whatever the page says (a build of 0.16.0 or
earlier ran them in any build). Serve the meta from development servers.

Each frame is judged by the frame the display promised for it. A ProMotion
screen runs at 120 Hz while something moves and drops to 60 or less when nothing
does, so `expectedMs` is the median promised frame and a still page is not
"late". A build of 0.16.0 or earlier judged every frame by the fastest rate and
reported a still page on a 120 Hz screen as half its frames late. The app itself
is held to 60 Hz unless its Info.plist sets `CADisableMinimumFrameDurationOnPhone`. A
browser has no app and sends nothing; an app of 0.12.5 or earlier sends nothing.
The app cannot see tiles WebKit failed to draw in time (blank blocks while
scrolling); they come from what the report does show: too many nodes, too many
pixels, too many layers.

### Dictation

An extension (docs/extensions.md): the first of the things the app adds to HTML.
A Phoenix app can use it in a line, from the Phoenix package:
`import {dictate} from "hyperkit/elixir/priv/static/dictation.js"`, with
`dictation.css` beside it.

An app whose Info.plist says why it uses the microphone
(`NSMicrophoneUsageDescription`) lets its pages turn speech into text with the
device's own speech models; there is nothing else to turn on. The words are heard on the
device and never leave it. Nothing is declared: a page that wants to offer it
looks for the object the app puts on `window`, before any of the page's own
scripts run:

```js
if (window.shellDictation) { /* show a microphone */ }
```

The `<html>` element also gets the `shell-dictation` class, so CSS can show
the control with no script. In a browser, and in an app without the
microphone, there is neither, and a page shows nothing (or offers a dictation of
its own: the Web Speech API, or audio sent to its server).

| `window.shellDictation` | Does |
|---|---|
| `available` | `true` |
| `state` | `idle`, `preparing`, `downloading`, `listening` or `stopping`: the last the app said |
| `start({locale, vocabulary})` | asks for the microphone if it has not been asked for, and starts listening. `locale` is a BCP 47 tag; without one, the device's language. `vocabulary` is words the person is likely to say that a model may not know (names, technical terms; up to 100), given to the model as its context. `silence` is how many seconds without a word heard end the session (`end` reason `silence`): 180 when not given, 0 for never |
| `stop()` | stops listening and lets the model finish what it heard: the last `transcript` and `end` follow |
| `cancel()` | stops at once; `end` follows with what was final by then |
| `status({locale})` | a promise of a `status` event: whether a session could start, before one is asked for. Its `state` is the app's session, whichever screen started it |
| `claim()` | takes the running session, whichever screen it is on: its words come to this page from now on (`claimed`), and the page that had them hears `handoff` |
| `inputs()` | a promise of an `inputs` event: the microphones, which one is picked, and which one hears |
| `select(id)` | pins a microphone (an `id` from `inputs()`), or `null` for the system's. Kept by the app. A session running moves over to it without stopping |
| `meter(on)` | while a page shows the choice, `meters` events say how loud each input is. Lasts 8 seconds unless asked again: call it every few seconds while the choice is open, and `meter(false)` when it closes |

The app answers with `shell:dictation` window events, the `detail` of each
naming its `type`:

| `type` | `detail` | When |
|---|---|---|
| `status` | `permission` (`undetermined`, `granted`, `denied`), `available`, `engine`, `locale`, `installed` (the language's model is on the device), `state` | answering `status()` |
| `state` | `state`, `engine`, `locale` | the session moved. `downloading` is the language's model being fetched, the first time only |
| `transcript` | `final`, `volatile`, `text` (the two together), `isFinal` | words were heard. `final` is all the session has settled on; `volatile` is the model's guess at what follows, which it will revise. Show both, the guess lighter |
| `level` | `level`, from 0 (quiet) to 1 | about twenty times a second while listening: draw a microphone that moves with the voice |
| `error` | `code`, `message` | `denied` (no microphone), `unavailable` (no model for the language, or no microphone), `busy` (already listening), `failed` |
| `claimed` | `state`, `final`, `volatile`, `engine` | this page took the session (`claim()`): what it heard before was another page's |
| `handoff` | | another page took the session: this page hears no more of it, and keeps what it heard |
| `shown` | `state` | this page's screen came back into view: `listening` means a session is running, and the page may `claim()` it |
| `inputs` | `inputs` (each `id`, `name`, `kind`, `default`), `selected` (the pinned `id`, or `null`), `using` (the `id` a session hears or would hear through), `missing` (the pinned microphone's name, when it is not connected), `connecting` (the `id` being opened, from the pick until it hears: an iPhone over Continuity can take seconds), `meters` (whether every input can be measured at once) | answering `inputs()`, and to every page when a microphone comes or goes, the system's input changes, or the pin moves |
| `meters` | `levels`: `id` to 0...1 | about fifteen times a second while `meter()` lasts |
| `end` | `text`, `reason` | the session is over. `reason` is `stopped`, `cancelled`, `error` (also when the system takes the microphone and it does not open again within about twelve seconds, as in a call; a passing interruption, such as a web view's audio coming or going, only reopens it), `taken` (another screen started one), `silence` (no words heard for the `silence` given to `start`, 3 minutes by default), or `asleep` (the device was put to sleep, below; 0.32) |

A session goes on while the app is in the background, as when the person
switches to another app (an iOS app needs the `audio` background mode for the
microphone to stay open), but not while the device sleeps: nobody is there to
dictate, and what a room says after is not their message. A phone does not
lock itself while it listens (as a call keeps it awake), and a phone locked by
a press ends the session with reason `asleep`, keeping what was said until
then; so does a Mac whose screen sleeps or locks, or that goes to sleep. With
no passcode an iPhone does not say it has locked, and listening goes on there.
A page that wants a phone to sleep sooner gives `start` a shorter `silence`:
the session ends, and the phone locks on its own schedule. A build of 0.31 or
earlier listened on through a locked screen and let a phone lock itself. The
page is handed what it missed when the app comes back: the
newest transcript, and every state, error and end, without the levels. The
same page loaded again (WebKit may let a page's process go while the app is
away) keeps the session: `status()` answers `state: "listening"`, and the
page can listen for its events again without starting one. A build of
0.18.0 or earlier ended a session when the app went to the background, and
on any new document. With Bluetooth headphones on, the app never
records through them: they keep playing (music goes on, unbroken) and the
device's own microphone hears. A build of 0.18.1 or earlier turned AirPods
into a telephone for as long as it listened, and 0.18.2 to 0.19.0 recorded
through AirPods that could, which cut out what they played as listening
started and stopped.

`engine` is `speech` where the device has the newer transcriber and
`dictation` (the keyboard's) where it does not. One session runs in the whole
app at a time, and it follows the person, not the screen: a screen covered or
put aside does not end it. A page that should hear it (one with a box to
type into) claims it when it loads with `status()` saying `listening`, and
when its screen comes back (`shown`); a page that has nowhere to put words
leaves it with the page that had it. A page loaded before it is shown (a
link's head start as a finger comes down, a held link's preview) is answered,
and may take it, only once its screen is shown; a build of 0.27.1 or earlier
let such a hidden page take it, so a finger on an agent in a phone's drawer
could send the words to a page nobody saw. `stop()` from any page ends it. A page
should keep what `end` and `handoff` leave it: the text is not said again.
A build of 0.18.2 or earlier ended a session when its screen was covered or
put aside (`reason: "hidden"`). A build of 0.19.1 or earlier also ended it when the
screen that started it loaded another address (`reason: "navigated"`), even
with the person talking into another screen, and on any audio interruption
notice, including one ending.

On an iPhone, listening is felt and heard as it starts and stops: a tap, and
the system's recording tones, played on the app's audio session at the media
volume, mixed over whatever plays (music in AirPods goes on). A build of 0.27.1
or earlier played them as system sounds, which the ring switch silences and
which were not heard with AirPods playing.

The system's input is the default, followed as it changes (a session
moves with it). A pinned microphone hears whenever it is connected; while it
is not, the system's input does, and the pin is kept. `kind` is `builtIn`,
`usb`, `bluetooth`, `headset`, `phone` (an iPhone over Continuity),
`display`, `car`, `virtual` or `other`. A Mac measures every input at once
(`meters: true`), but never opens a Bluetooth or Continuity microphone only to
measure it: AirPods would turn into a telephone and the iPhone's microphone
would wake. Those, and every input on an iPhone (which hears through one at a
time), move only while a session hears through them. iOS lists what
`AVAudioSession` offers; with Bluetooth headphones on, it offers no Bluetooth
microphone (see above). A microphone is opened away from the app's main thread, so a slow one never stalls the page. A build of 0.19.4 or earlier has no `inputs()`. A session hears for as long as words keep coming, from anyone; after 3 minutes with none (a hum or a fan is not words) it ends itself, keeping what it heard. A build of 0.22.0 or earlier listens until it is stopped.

A Mac app also needs the `com.apple.security.device.audio-input`
entitlement, or every session ends in `denied`. An app of 0.17.1 or
earlier has no `window.shellDictation`.

### Purchases

An extension (docs/extensions.md). A page sells through the App Store: the
server names the products, the app asks the store about them and shows the
system's sheet, and what was bought comes back as the transaction Apple
signed. The app knows no product, keeps no record and unlocks nothing; the
server does, once it has verified what it was handed. A Phoenix app has it
as a module, from the Phoenix package:
`import {products, buy} from "hyperkit/elixir/priv/static/purchases.js"`.

Nothing is declared and there is nothing to turn on: an app with a bundle
identifier, which is what the App Store knows it by, offers it. A page looks
for the object the app puts on `window`, before any of the page's own scripts
run:

```js
if (window.shellPurchases) { /* offer to buy here */ }
```

The `<html>` element also gets the `shell-purchases` class, so CSS can show
a button with no script. In a browser there is neither, and a page sells its
own way (a checkout of its server's) or not at all. The server cannot tell
from a request whether the app has it; the page can.

Every method is a promise, and none rejects.

| `window.shellPurchases` | Answers |
|---|---|
| `available` | `true` |
| `products(ids)` | a list, in the order asked, of what the App Store knows of those product ids. An id it does not know is absent; a store that cannot be reached is an empty list |
| `buy(id, {account})` | shows the system's sheet for one product, and answers how it went (below). `account` is optional: a UUID the server knows this person by, which Apple signs into the transaction (`appAccountToken`), so the server can tell whose purchase it was handed. Anything but a UUID fails without the sheet |
| `current(ids)` | a list of purchases: what the customer is entitled to now among those ids, or all of it with none given. A subscription that renewed has its newest transaction here |
| `restore(ids)` | asks the App Store afresh, which may ask the person to sign in, then answers as `current` does. For a button the person presses, never on load |
| `manage()` | shows the system's page for the person's subscriptions, and answers `true`: on an iPhone or iPad once it is closed (ask `current()` again), on a Mac as it opens, in the App Store |

A product, as the store describes it to this customer in their language and
currency:

| Field | Is |
|---|---|
| `id` | the product id asked for |
| `name`, `description` | as written for the App Store |
| `price` | the price as the store writes it (`"$4.99"`, `"4,99 €"`): show it as it is, and do no sums with it |
| `period` | a subscription's term, `{unit, count}` with `unit` one of `day`, `week`, `month`, `year` (`{unit: "month", count: 1}`); `null` for what is bought once |
| `intro` | an introductory offer, only when this customer may still take it, else `null`: `{kind, period, price}`. `kind` is `free_trial`, `pay_as_you_go` (the lower `price` each term, for `period` in all) or `pay_up_front` (`price` once, for the whole `period`). `period` is the whole length of the offer |

What `buy` answers:

| `status` | With | When |
|---|---|---|
| `bought` | `id`, `receipt`, `expires` | the person paid, and the device checked Apple's signature |
| `cancelled` | | the person closed the sheet |
| `pending` | | someone else must approve it (Ask to Buy, the bank). If they do, it arrives as a `purchase` event, perhaps days later |
| `failed` | `reason`, words saying why | the store could not be reached, does not know the product, or the purchase is not allowed |

A purchase, wherever one appears, is `{id, receipt, expires}`: the product's
id; `receipt`, the transaction as Apple signed it (a JWS, the
`jwsRepresentation` of StoreKit's verified transaction); and `expires`, when a
subscription's paid term ends, in milliseconds since 1970, or `null` for what
does not end.

**The receipt is for the server.** The page posts it to its server, and the
server verifies Apple's signature (the certificate chain in the JWS header,
up to Apple's root) and reads the product, the expiry, the account token and
whether it was refunded from the signed payload, before it unlocks anything.
A page is handed whatever a person's device cares to hand it: `status`, `id`
and `expires` beside the receipt are for showing, and a server that believed
them, or a receipt it did not verify, would give away what it sells. The
check the device makes (only a transaction StoreKit calls verified is ever
handed over) does not stand in for the server's.

The app tells the App Store a purchase is delivered (finishes the
transaction) once the page has been handed it. A page that went while the
sheet was up was handed nothing; the store offers the purchase again, as a
`purchase` event at a later launch, and `current()` has it meanwhile.

Under the object, the app answers with `shell:purchases` window events, the
`detail` of each naming its `type`, and an answer carrying the request's own
`id` (a number) back. The object turns those into the promises above; a page
needs the events only for the one that answers nothing:

| `type` | `detail` | When |
|---|---|---|
| `purchase` | `purchase`: `{id, receipt, expires}` | the App Store said something on its own: a subscription renewed, a pending purchase was approved, one was bought on another device, or one was refunded or revoked (the signed payload says so). Post the receipt to the server as for `buy` |
| `products` | `products`, and `error` when the store could not be reached | answering `products()` |
| `buy` | `status`, with `purchase` or `reason` | answering `buy()` |
| `current`, `restore` | `purchases`; for `restore`, `error` when the store could not be asked afresh | answering them |
| `manage` | | answering `manage()` |
| `unknown` | `op` | the page asked for something this build does not know |

The app listens to the App Store for as long as it runs. A `purchase` event
goes to every page that has asked about purchases (called any method above)
and is still loaded; one that arrives with no such page is kept until a page
asks, and is not finished until one has heard it. A page that was away
(the app in the background, the device asleep) asks `current()` when it is
shown again rather than trust that it heard everything.

Testing a purchase needs the App Store: a sandbox account or TestFlight, or
a StoreKit configuration file in the app's own scheme. Hyperkit ships none
and needs none. On a Mac, `manage()` opens
`https://apps.apple.com/account/subscriptions`. A browser and an app of
0.34 or earlier have no `window.shellPurchases`.

## 6. When something is wrong

- An unknown attribute, value or header is ignored. The page loads as a page.
- A server that declares nothing gives a working browser in a native window.
- A new server works with an old app: the old app ignores what it does not know.
- The app has one screen of its own, shown in a page's place when the page
  cannot be: the network is gone or too slow (or the load failed some other
  way), the network has put its own
  sign-in page there (a captive portal), the server's
  `X-Shell-Minimum-Build` is above the app's build (an update card), or the
  page's web process has ended four times in a minute.

A page's `confirm()` and `alert()` show the system's alert on the page's
window (0.36.6). Earlier the app answered every `confirm()` with "no" and
showed nothing, so a button that asks before it acts (Rails' and Phoenix's
`data-confirm`) did nothing in an app. `prompt()` is not answered.

## 7. By framework

### Phoenix LiveView

Supported, and what Hyperkit is tested against. Nothing to add beyond the
markup: LiveView fires all four events and keeps its socket at
`window.liveSocket` in a generated app. Use `push_event(socket, "shell-action",
%{name: "..."})` for a native action. See the [guide](../README.md).

The [Elixir package](../elixir/README.md) in this repository does the server's
few parts that are code: `Hyperkit.Shell.app?/2` and `build/2` read section 2's
user agent from a request or a LiveView socket (list `:user_agent` in the
endpoint's `connect_info`), `Hyperkit.Probe.Plug` takes and keeps the reports of
"How a screen performs", `Hyperkit.Components` writes section 3's attributes
as function components (`<.shell_tabs>`, `<.shell_header>`, `<.shell_menu>`,
`<.shell_sidebar>`), `Hyperkit.Shell.put_present/2` and `put_minimum_build/2`
send its headers, and `Hyperkit.Images` serves pictures at the size they are
shown. None of it is needed to speak the protocol.

### Rails

Not yet run. Full page loads need only the markup. With Turbo Drive, add an
adapter:

```js
// app/javascript/hyperkit.js
let first = true
document.addEventListener("turbo:load", () => {
  if (first) { first = false; return }   // the first load is a real document
  window.dispatchEvent(new CustomEvent("phx:navigate", {
    detail: { href: location.href, patch: false, pop: false }
  }))
})
document.addEventListener("turbo:visit", () =>
  window.dispatchEvent(new CustomEvent("phx:page-loading-start", { detail: { kind: "redirect" } })))
document.addEventListener("turbo:render", () =>
  window.dispatchEvent(new CustomEvent("phx:page-loading-stop")))
```

```erb
<%# app/views/layouts/application.html.erb %>
<nav data-shell-tabs>
  <%= link_to "Inbox", inbox_path, data: { shell_tab: "inbox", shell_icon: "bubble" },
        aria: { current: ("page" if current_page?(inbox_path)) } %>
</nav>
```

```ruby
# A flow in a sheet
class BillingController < ApplicationController
  before_action { response.headers["X-Shell-Present"] = "sheet" }
end
```

A link with Turbo's `data-turbo-method` or rails-ujs's `data-method` names a
method, and is never pushed for going deeper (section 3, "Links with no
word"). A build of 0.38.2 or earlier pushes a deeper `data-turbo-method` link
as a new screen, which loads it with a `GET`; for those builds give such a
link `data-shell="inline"`.

Open questions for Rails: Turbo Frames change part of a page without
`turbo:load`, which the DOM observer should cover; Turbo's own link handling
runs alongside the script's click handler and the two have not been tried
together; Action Cable has no `disconnect` and `connect` pair at
`window.liveSocket` unless you put one there.

### Laravel

Not yet run. Blade with full page loads needs only the markup.

```blade
{{-- resources/views/layouts/app.blade.php --}}
<nav data-shell-tabs>
  <a href="{{ route('inbox') }}" data-shell-tab="inbox" data-shell-icon="bubble"
     @if(request()->routeIs('inbox')) aria-current="page" @endif>Inbox</a>
</nav>
```

```php
// A flow in a sheet
return response()->view('billing.show')->header('X-Shell-Present', 'sheet');
```

With Livewire's `wire:navigate`:

```js
document.addEventListener("livewire:navigate", () =>
  window.dispatchEvent(new CustomEvent("phx:page-loading-start", { detail: { kind: "redirect" } })))
document.addEventListener("livewire:navigated", () => {
  window.dispatchEvent(new CustomEvent("phx:page-loading-stop"))
  window.dispatchEvent(new CustomEvent("phx:navigate", {
    detail: { href: location.href, patch: false, pop: false }
  }))
})
```

With Inertia, dispatch the same events from `router.on("start")`,
`router.on("finish")` and `router.on("navigate")`.

### Anything else

Send the markup and the headers. If the URL changes without a page load,
dispatch `phx:navigate` after the new content is in the document.

## 8. Parts that still assume one app or LiveView

These are in the code today and are honest limits, not design:

- A link with `data-phx-link="patch"` or `data-phx-link-state="replace"` is
  never pushed for going deeper, and on a wide window a `patch` link loads in
  place even when it says `push`. A link with any `data-phx-link` is never
  taken for a file to look at. Those are LiveView's attributes; other
  frameworks have no way to say the same thing yet except `data-shell="inline"`.
- A screen not showing is told to let go of its connection through
  `window.liveSocket` (section 5), LiveView's name for its socket. The kinds
  of `phx:page-loading-start` the app reads, `redirect` and `error`, are
  LiveView's too.
- `data-shell-item="account"` is the person, as the first app's header drew
  them (section 3, "The page's header").
- The header's title and line are still read from elements marked
  `data-scope-name` and `data-scope-sub`, the first app's names. They are legacy:
  mark them with `data-shell-title` and `data-shell-subtitle` instead.
- A tab with the id `account` is still taken as the person, as
  `data-shell-account` says; `data-shell-account="false"` opts out. A build
  of 0.1.2 or earlier reads only the id.
- With no `<meta name="shell:account">`, the account a page belongs to is
  read from a `/users/<number>` segment: in the first tab whose href has one,
  in the page's order, else in the page's URL. That is the first app's URL
  shape, and legacy.
- The id `facet-rail` is still read as the page's sidebar. It is the first
  app's, and legacy: declare a sidebar with `data-shell-sidebar` instead.
- The short icon names (`bubble`, `gear`) are a map in the app
  (`ShellIconMap`), and it holds the first app's words for a switcher's
  button too: `workspaces` and `accounts` draw the swap glyph. A server that wants another glyph names the SF Symbol
  itself, which is Apple's vocabulary, not a portable one.
- A sidebar pane's row takes the main pane there by clicking a hidden link
  marked `data-phx-link="redirect"`, in `[data-phx-main]` when there is one:
  a live navigation in LiveView, and an ordinary link (a page load, or your
  framework's own handling of a click) anywhere else.
- The app is Apple platforms only. There is no Android or desktop Chromium
  client.

## 9. A server checks itself

Open the app against your server and confirm:

1. With no declarations at all, every page loads and links work.
2. The `<nav data-shell-tabs>` shows as the native tab bar, and your web tab
   bar is hidden on a phone.
3. Each tab keeps its place when you switch away and back.
4. A `data-shell="sheet"` link opens a sheet, and its last page closes it.
5. Back from a pushed screen returns to the screen beneath, scrolled where it
   was.
6. The same pages work in Safari with nothing native around them.
7. If you declare panes: on a Mac each column is its own page, a sidebar row
   moves the main pane in place, and narrowing the window puts the inspector
   away, then folds the sidebar, with the main pane's title still there.

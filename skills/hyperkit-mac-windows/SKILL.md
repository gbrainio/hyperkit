---
name: hyperkit-mac-windows
description: Use when a Hyperkit Mac (or iPad) app should open several windows, with Command-N and Command-click on a link, each window its own navigation. Covers one model per window, window requests and kinds (main, page), tabbing, and saved places.
---

# Several windows

The README shows the code ("For several windows"). This is the checklist.

## One model per window

- Make the `ShellStackModel` inside the window's content view, not in the
  `App`. One model drives one window; two windows on one model fight over its
  web views.
- Use `WindowGroup(for: ShellWindowRequest.self)` for windows a page asks
  for, and a plain `WindowGroup` for a launch and Command-N. A window with
  no request calls `start()`; one with a request calls `open(request)`.
- Never work out what a window is for from its URL or from what its page
  says. The request says (`kind`), and the model lives by that kind's rules.
- Keep the model in `@State` in that view so it lives as long as the window.

## Opening a link in a new window

- Set `configuration.openWindow = { openWindow(value: $0) }` from the view's
  `@Environment(\.openWindow)`. Until it is set, nothing opens a window.
- A same-origin link clicked with Command (or the middle button) then opens a
  window at that address. That is the web's own convention, so there is no
  attribute to add to links. Another origin still goes outside.
- A plain `target="_blank"` link still pushes in the same window.
- A link that says `data-shell="window"` opens a window too, with no
  modifier: a page that stands by itself (settings, a log, a permalink). The
  request's kind is `page`. On a phone or an iPad it is a sheet.

## A page window

A page window is a sheet that is a window. Hyperkit holds it to these rules;
the app does nothing for them:

- No sidebar and no tabs, whatever a page loaded in it declares, and nothing
  of it is remembered for the next launch.
- `data-shell="dismiss"` (a Done or Close link, or the server clicking one
  when the work is finished) closes the window.
- Its pages declare the flow as a sheet's do (`data-shell-present="sheet"`),
  which is also what makes them a sheet on a phone. Once one has, a page that
  does not is the landing: the window closes and the window that opened it
  shows that page. A push inside the flow loads in place.
- A page window whose pages never declare a flow (a conversation in a window
  of its own) keeps its links: a push pushes, nothing lands.
- Size is the app's: give page windows a scene of their own with
  `.defaultSize`. Do not move or size a window after it is on screen.

## Tabbing

macOS offers to merge windows into tabs. If the app wants windows, not tabs,
turn automatic tabbing off at launch:

```swift
NSWindow.allowsAutomaticWindowTabbing = false
```

## A saved place per window

Each model remembers its place under the same keys in its `defaults`, so a
cold start opens where the last window was. To keep windows apart, give each
window's model its own `UserDefaults(suiteName:)`, named from a stable window
identifier the app keeps (for example a `@SceneStorage` UUID), before
`start()`.

## Shared and not shared

- Shared: cookies (every window is signed in), the theme colour remembered
  per origin.
- Not shared: web views, navigation stacks, warm screens (one set per window).

## Panes in a window

- Each window's split is its own: sidebar width, fold and inspector follow the
  window's model. The sidebar a server declared is remembered per server, so a
  launch opens split.
- A window narrowed past its columns puts the inspector away, then folds the
  sidebar; widened, they come back. Check both directions with the mouse:
  a programmatic `setFrame` ignores the window's minimum and proves nothing.
- The bus (`shellBus`) never crosses windows: a file dropped in one window's
  sidebar reaches only that window's main pane.

## Check

1. Command-N three times, navigate each window differently, and confirm each
   keeps its own stack.
2. Command-click a same-origin link: a new window at that page.
3. Click a `data-shell="window"` link: the window appears once, already as
   it will stand, with no sidebar at any moment. Its Done closes it; a link
   out of it shows in the window you came from.
4. Quit and reopen: each restored window opens at its own place if per-window
   defaults are set.

## Repeated layout

For a constraint exception, count `NSWindow.updateConstraintsIfNeeded()`
calls in an isolated window during repeated DOM edits, then change a real
declaration as a control. Verify that the page received the edits. A test
bundle without microphone permissions may need the dictation script injected
for synthetic transcript events. Record the OS build alongside the counts.

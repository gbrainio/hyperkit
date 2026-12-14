---
name: hyperkit-mac-windows
description: Use when a Hyperkit Mac (or iPad) app should open several windows, with Command-N and Command-click on a link, each window its own navigation. Covers one model per window, openWindow and start(at:), tabbing, and saved places.
---

# Several windows

The README shows the code ("For several windows"). This is the checklist.

## One model per window

- Make the `ShellStackModel` inside the window's content view, not in the
  `App`. One model drives one window; two windows on one model fight over its
  web views.
- Use `WindowGroup(for: URL.self)`. Command-N opens a window with no URL,
  which calls `start()`; a window opened for a link has a URL and calls
  `start(at:)`.
- Keep the model in `@State` in that view so it lives as long as the window.

## Opening a link in a new window

- Set `configuration.openWindow = { openWindow(value: $0) }` from the view's
  `@Environment(\.openWindow)`. Until it is set, nothing opens a window.
- A same-origin link clicked with Command (or the middle button) then opens a
  window at that address. That is the web's own convention, so there is no
  attribute to add to links. Another origin still goes outside.
- A plain `target="_blank"` link still pushes in the same window.
- A link that says `data-shell="window"` opens a window too, with no
  modifier: a page to watch beside the others (a log, a permalink). It opens
  as that page alone, never split from the remembered sidebar, and it is not
  remembered for the next launch (`opensAlone`). On a phone or an iPad it is
  a sheet.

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
3. Quit and reopen: each restored window opens at its own place if per-window
   defaults are set.

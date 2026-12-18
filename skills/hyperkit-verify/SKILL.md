---
name: hyperkit-verify
description: Use after any change to a Hyperkit app or to the server pages it shows, before calling the work done. Walks protocol section 9 in a simulator and the same pages in a browser, says what to screenshot and what needs a real device.
---

# Verifying a Hyperkit app

Tests prove the contract; this proves the app. Build and launch the current
code first: an app already on the simulator may be older than the source.

## In a simulator (phone, then iPad or Mac)

Walk `docs/protocol.md` section 9, in order, and screenshot each:

1. A page with no declarations loads, and its links work.
2. The tab bar (if any) is native, and the web's own is hidden on a phone.
3. Each tab keeps its place when you switch away and back.
4. A sheet link opens a sheet; its last page closes it and the screen beneath
   shows the landing.
5. Back from a pushed screen returns to the one beneath, scrolled where it was.

(Item 6, the same pages in a browser, is the next section.) Then the app's own parts:

- On a large phone open and close the drawer, then rotate both ways.
  With the drawer open, check the background behind the status bar and
  home indicator and the entire bottom action. A clip meant for the
  leading edge can also cut off both ends of the page.
  In both landscape orientations compare pixels inside the leading safe
  inset with the open drawer background. Use a contrasting main page.
  Close and reopen at each orientation and rotate back to portrait.
  Check the leading toolbar button, both safe edges and the width of the
  main page. An inline sidebar must stay hidden even above 767 points.
- The header: title and line in the bar, not over the back button when long;
  page buttons drawn as toolbar buttons.
- The title's switcher, if any: opens at once; choosing an item does not add
  a back button.
- Held links: a link that says how it opens previews its page when pressed
  and held, opens there when the preview is tapped, and opens nothing when
  let go (see `hyperkit-held-links` for the full walk).
- Light and dark: the bar's colours, `accent-color` tint, the launch colour.
- A wide window (iPad landscape or Mac): the toolbar has the title, the
  sections and every item the page declares; no header of the page's shows.
- Panes, if the page declares them (`data-shell-pane`), on a Mac or a
  full-width iPad:
  - delay only the sidebar response for seven seconds on first launch. The main page should be usable while the sidebar shows progress, with no shift when it arrives.
  - three columns, and the page's own copies hidden from the first frame;
  - a sidebar row takes the main pane there in place, and the inspector
    follows the main page;
  - drag the window narrower by hand: the inspector goes, then the sidebar
    folds, and the main pane keeps its title; widen and they come back;
  - scroll the main pane up and down: no column moves;
  - fold the sidebar: the page's title clears the window's buttons;
  - a message on `shellBus` from the sidebar arrives in the main pane.

The simulator's appearance setting changes what the bar draws: a page that
does not follow dark mode looks wrong in a dark simulator. Check the setting
before calling a colour a bug.

## In a browser

Open the same pages at phone width (about 390px) and desktop width:

- Nothing native-only shows: no hidden navs, no empty headers.
- Every link works as a link; warm and menu links go to real pages.
- Screenshot both widths next to the app's.

If a change made the web differ, undo it.

## What a simulator cannot show

Say these were not checked unless a device was used:

- Real network conditions: a slow or dropped connection, the reconnect.
- Background suspension timing, push notifications, the badge.
- Sign-in flows that hand off to the system (Sign in with Apple, passkeys).
- Performance on an older phone, and memory with warm screens open.
- App Store and TestFlight builds (see `hyperkit-ship`).
- The keyboard moving the document: what WebKit does to a web view's scroll
  view when a field is focused, and anything native that holds or restores
  it. A hold of the document's scroll view passed every simulator check and
  on a phone left the field at the top over a blank page (0.33.0, pulled in
  0.33.1). Ship such a change only after a device walk.

## Report

List what was walked, with the screenshots, what failed, and what was not
verified and why.

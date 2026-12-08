---
name: hyperkit-verify
description: Use after any change to a Hyperkit app or to the server pages it shows, before calling the work done. Walks protocol section 9 in a simulator and the same pages in a browser, says what to screenshot and what needs a real device.
---

# Verifying a Hyperkit app

Tests prove the contract; this proves the app. Build and launch the current
code first: an app already on the simulator may be older than the source.

## Hyperkit's own harness first

A change to Hyperkit itself: run `Examples/Harness/test.sh` (README, "Tests").
It taps through every kind of screen on an iPhone simulator and the Mac and
fails on any screen without a drawn way out, or whose `data-shell-drawn` is
not what the platform draws. Add a fixture and a walk for a new kind of
screen.

## In a simulator (phone, then iPad or Mac)

Walk `docs/protocol.md` section 9, in order, and screenshot each:

1. A page with no declarations loads, and its links work.
2. The tab bar (if any) is native, and the web's own is hidden on a phone.
3. Each tab keeps its place when you switch away and back.
4. A sheet link opens a sheet; its last page closes it and the screen beneath
   shows the landing.
5. Back from a pushed screen returns to the one beneath, scrolled where it was.

(Item 6, the same pages in a browser, is the next section.) Then the app's own parts:

- The header: title and line in the bar, not over the back button when long;
  page buttons drawn as toolbar buttons.
- Every screen reached has a way out the app drew (‹, ✕, Done), and taking
  it gets back. A page loaded in place on a root has ‹ at every width.
- `data-shell-drawn` on each page (Safari's Web Inspector, or a readout on
  the page) lists exactly what the bar shows, and nothing the page hid is
  missing from the bar, at a phone's width and a wide one.
- The title's switcher, if any: opens at once; choosing an item does not add
  a back button.
- Held links: a link that says how it opens previews its page when pressed
  and held, opens there when the preview is tapped, and opens nothing when
  let go (see `hyperkit-held-links` for the full walk).
- Light and dark: the bar's colours, `accent-color` tint, the launch colour.
- A wide window (iPad landscape or Mac): the page keeps its masthead and rails;
  the toolbar has the title and sections.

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

## Report

List what was walked, with the screenshots, what failed, and what was not
verified and why.

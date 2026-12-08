---
name: hyperkit-debug
description: Use when a Hyperkit app shows the wrong thing and the cause could be either side of the seam, the page or the native frame (a page at the wrong scroll position or width after a screen opens, a tap that does nothing, a link that opens the wrong way, a blank screen). Covers finding which side it is before changing either, and the traps met while testing in a simulator.
---

# Finding which side a fault is on

A Hyperkit app is two programs that share a web view. A fault at the seam
looks the same from both sides, and a guess fixes the wrong one. Measure
first.

## Put a readout on the page

When a page ends up somewhere it should not (wrong place, wrong width, blank),
make the page say what happened to it, on screen, where a screenshot shows it:

- A small fixed box that appends one line per event: `resize`, `scroll`, a
  `ResizeObserver` on the element in question, `visibilitychange`, the
  framework's own page events.
- Each line: the window's size, the element's size, the scroll offset.

Then do the thing and screenshot. The order of the lines is the answer. A
web view moved from one native view to another can be given no size at all
for a moment, and a page that scrolled to its place by an offset is then at
the start; the readout shows the width go to 0 and back, which no amount of
reading the page's code would.

Take the readout out before anything is committed, and rebuild whatever the
app loads its pages from (a packaged server, a cached bundle): a build made
while it was in still has it.

## Which side

- The same page in a browser at the same width does it too: the page.
- Only in the app, and the readout shows sizes or events a browser never
  gives: the frame. Fix it in Hyperkit, generally, not in the page.
- Only in the app, and the readout shows nothing odd: what the app did with
  a link or a declaration. Check the page's declarations against
  `docs/protocol.md` before the Swift.

A fix on the page for a fault in the frame holds only for that page. Undo
any such attempt once the real cause is found.

## Working on Hyperkit from an app

Point the app's package at a local checkout while you work (`path:` in place
of `url:` and the version), and put the pin back before the app is committed:
note the original lines somewhere first. After changing the pin, clear the
resolved-packages file and the derived source packages, or the old version
is built.

## Simulator traps

- A launch argument such as `-someKey value` overrides the stored default of
  that name for the whole run: the app can write a new value and still read
  the argument's. To test a stored setting, write it into the app's defaults
  on the simulator and launch with no argument.
- Opening an `http` URL from the command line opens the browser, not the
  app.
- The first tap after launch can land before the page is ready and be lost.
  Screenshot, then tap.
- An app already installed may be older than the source. Build, install and
  launch before judging anything.
- Tests pass against the contract, not the app. A new way of opening a link
  needs walking in the app, from every kind of screen a link can be on.
- A size Hyperkit sets from what it measures (a sheet sized to its page)
  can size itself without end. Inside a sheet, positions move with the
  sheet's slide, and the stack's height and its page's are laid out apart:
  read sizes, and only once both have stood still. Log every reading and
  look for values that come back round.
- No tap tool on the simulator: a test page can click its own link after a
  delay (`a.click()` goes through the app as a finger's tap does), started
  from a query string the app's launch URL carries.
- A page's `focus()` does not raise the keyboard (no user gesture, and the
  simulator has a hardware keyboard attached). For anything with the
  keyboard up, give the throwaway host app a UI test target and tap the
  field and the link there. Record with `simctl io <device> recordVideo` and
  tile the frames with ffmpeg: a screenshot takes over a second and misses
  what happens while a sheet rises.
- A new web view in the simulator takes seconds to report, so a page reports
  long after its sheet has arrived; on a phone it reports while the sheet is
  still rising. To catch that timing, warm the page and have it make its
  declaration on its first resize.
- A sheet's safe area takes in the keyboard and the sheet's own slide, and
  a page in it shrinks by the keyboard: size nothing from them. A sheet
  given a new height while it rises, while the keyboard moves or while it
  closes was stood the whole screen tall by UIKit; change it only once it
  is still (`SheetFit.Settle`).

- A control the page hid is gone from the screen, and nothing native
  replaced it: read `data-shell-drawn` on `<html>` (Web Inspector, or a
  readout the page prints) before reading either side's code. A page that
  hides by `shell-native` or `shell-toolbar` is guessing; the attribute says
  what the bar drew, budget and all.
- A UI test reads every lane, shown or not: a tab not showing is faded out,
  not removed, and the web content of its page is still in the tree XCUITest
  sees, under the same names as the page in view. `firstMatch` then taps
  the hidden page's link at its place, which on screen is whatever stands
  there. Put a readout on each page that names it, and tap the newest web
  view's link (`Examples/Harness` does both).
- Pipe `xcodebuild test` to a log file, not to `head` or `grep | head`: the
  pipe holds every line until the run ends, and a run that hangs on its first
  test looks like one that has not started.
- `xcodebuild test` shuts down the simulator it was given when the run is
  stopped; boot it again before `simctl install`.

## Mac traps

- A UI test's `click()` lands on the centre of a control, so a control that
  takes clicks only on its drawn glyph passes it and fails a person. A
  plain-style SwiftUI button over a web view (a framed symbol, a glass circle
  behind it) took a click only on the strokes of its ✕; a click anywhere
  else in the circle went to the page. Click off-centre too
  (`coordinate(withNormalizedOffset:)` near the edge), and give a control a
  bordered or glass button style, whose whole capsule is the button.
- A Mac sheet's navigation stack draws its title in a bar and nothing else:
  `.navigation`, `.principal` and `.primaryAction` items are dropped, and
  `.automatic`, `.cancellationAction` and `.confirmationAction` go to the
  sheet's foot. Read a sheet's tree (`app.sheets.firstMatch.debugDescription`)
  before trusting a toolbar item to be there; the sheet window's `toolbar` is
  nil, and the main window's toolbar, with the page beneath's title, shows
  above the sheet.
- A throwaway macOS host app with a UI test target drives the Mac when no
  one is at it: `xcodebuild test` activates the app, clicks and types. It
  needs the display awake and unlocked.

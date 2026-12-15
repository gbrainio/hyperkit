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

## Native columns

- A column of a split (a pane) moving or jumping is the frame's, not the page's:
  a `ResizeObserver` in the page sees nothing while the column around it
  changes. Log the native widths instead (`onGeometryChange` on the column,
  appended to a file), make it happen, and read the log. Take it out after.
- Anything that redraws the whole stack (a published value with an
  `.animation` on the root) relays the split out: look for state a phone needs
  that a wide window changes for nothing. The inspector jumping to its widest
  on every change of scroll direction was the phone's bar folding.
- A programmatic resize of the window (`setFrame`) skips its minimum size:
  check what gives way with the mouse.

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
- A screen that shows white, with no bar of its own, and whose page says
  `document.visibilityState` is `hidden` while it is in the window, has lost
  its web view to another host: the newest `ShellWebHost` takes the web view,
  and SwiftUI makes hosts it never shows. Ask the page its visibility before
  anything else.
- An iPad in landscape: a script cannot rotate the simulator
  (`requestGeometryUpdate` is refused, and there may be no Simulator app),
  but a UI test can: `XCUIDevice.shared.orientation = .landscapeLeft` in a
  throwaway UI test target, which also taps the bar's real buttons and
  dumps `app.debugDescription` to say which bar each one is in. Portrait
  with `mainMinWidth` lowered stands three columns up, but is not landscape:
  the bar it showed was not the one an iPad drew.
- An iPad's middle column white, its bar drawn: a bar made visible from the
  split's first frame (before the page has spoken) left the main page's web
  view out of the window (0.36.0 work). Let the bar follow the page's first
  report. A page loaded as the whole window that had been split (a sheet's
  page navigated to as the root) comes out white too, since 0.35 or before.
- A web view's snapshot (`takeSnapshot` with a rect) draws only what is in
  sight: a rect half off the screen comes back with that half empty. Snapshot
  the part in sight and use that rect, not the element's.
- A UIKit animation without `.allowUserInteraction` swallows taps on what
  it moves: a viewer that grows open for 0.4 s could not be closed in that
  time. Walk "close it at once" with a UI test (`app.buttons["Close"]`), and
  watch the test server's log for the download being cut off.
- A WKDownload cancelled can still be asked where to save: a delegate
  that makes its folder there made it again after the look had removed it
  (a folder left per quick close-and-tap). Check a stopped flag first.
- A Mac whose screen is locked (`CGSSessionScreenIsLocked` in
  `CGSessionCopyCurrentDictionary()`) cannot run XCUITest (Automation Mode
  asks for a password), cannot bring an app forward, and its Quick Look
  panel neither closes nor hides. Drive a throwaway Mac host from inside
  instead (a timed script that clicks with `evaluateJavaScript` and posts
  the panel's `willClose`) and log `NSApp.windows`; Quick Look's preview is
  drawn out of process, so `cacheDisplay` of the panel shows nothing of it.
- To test looks under a bad link, serve solid-colour pictures (the page's
  at half brightness, the file at full) and read the middle pixel of a
  simulator screenshot: it says which picture is in view and whether its
  file is in. A test server that sleeps must still watch its socket, or a
  cancel during a stall looks like a request that never ended.
- A first frame that is wrong for a frame or two (a page under the status
  bar, a bar item that comes and goes, a column in the wrong place) is not
  seen in a screenshot. Film the launch (`simctl io recordVideo`), cut it
  to frames at 30 a second and list the frames that differ from the one
  before. Then log, with times, each navigation callback, each message
  from the page and each size a web view's host is given, and read the
  three against the frames. Ask of each message whether it was heard at
  all: a listener added at the document's end misses what a deferred
  script did before it (the first `phx:page-loading-start`), and a page
  as served can declare what the connected page does not.
- In a split, log `window.innerWidth` and the page's classes from the
  document's start. A column that lies partly under another has a safe
  area on that side, and a page can begin at the narrower width (and its
  phone layout) and change a few frames later.
- A column left empty after a layout changed shape (a root that came to
  stand in a split): look for two hosts of one web view. The new host is
  made while the old one is still in the window.

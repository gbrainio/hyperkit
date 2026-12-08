---
name: hyperkit-perf
description: Use when a Hyperkit app's screen drags, stutters, heats the phone, or shows blank blocks while scrolling. Covers turning on the screen's performance probe, reading its reports and heat map, and the fix for each kind of cost, measured before and after.
---

# A screen that drags

Measure before changing anything, and measure again after. The probe is in
the protocol, "How a screen performs": read it for the report's keys.

## Turn it on

Probes run only in a Debug build of the app (or one that sets
`ShellConfiguration.probes = true`), so run the app from Xcode, or set it for
a test build. Serve the metas from a development server only.

1. Give the server a route that takes a POSTed JSON report and keeps the last
   few per page (a file, a table, memory). No CSRF token comes with it.
2. Put `<meta name="shell:probe" content="/that/route">` on the pages in
   question, and `<meta name="shell:probe-heat" content="on">` to see the
   hotspots drawn over the page.
3. Use the screen the way the person does (scroll the long list, open the
   heavy page, wait while it updates). A report arrives every ten seconds.
4. Read the reports. Take both metas out when done.

In a Phoenix app, the `elixir/` package in the Hyperkit repository is steps 1
and 2: `forward "/probe", Hyperkit.Probe.Plug` in a pipeline with your sign-in
and no forgery check, `<Hyperkit.Components.probe path="/probe" />` in the
root layout, and `GET /probe` for the newest report of each page. Its
README says how.

## Read it

- `native.frames.hitchMsPerSecond` over 10, or `fps` well under the display's
  (`1000 / expectedMs`): the person feels it. `page.scrolling` is the page's
  side of the same thing, and the one to read for a list that scrolls inside
  the page.
- `native.thermal` at `serious` or worse: the phone is slowing itself down;
  something keeps it busy even when nothing moves. Look at
  `dom.changesPerSecond` and the hotspot with the highest `changesPerSecond`.
- The first `hotspots` entry is where to start. `onScreen: false` with many
  nodes is DOM that is kept but not seen.

## Fix by kind

- **Nodes** (thousands, a hotspot with most of them): keep only what is near
  the viewport. Window the list: add at one end, remove at the other, and keep
  the scroll position steady by the change in `scrollHeight`.
- **Pixels** (`dom.megapixels` in the hundreds, `oversizedImages`): serve
  pictures at the size they are shown, by `srcset` and a server that resizes
  and caches. A phone screenshot is 4 MP; thirty of them decoded is 120 MP.
  In Phoenix, `Hyperkit.Images.srcset/2` and `sized/3` from the `elixir/`
  package; give the `<img>` a `sizes` too, or the browser asks for the
  screen's width.
- **Layers** (`dom.layers`, a blurred bar or box over a scrolling list): every
  frame of the scroll draws what is under it again. Make it solid on a phone.
- **Changes** (`changesPerSecond` in the hundreds): something rewrites the page
  as data streams in. Batch it to once a frame (`requestAnimationFrame`), and
  never measure layout (`scrollHeight`, `getBoundingClientRect`) for each change.
- **Blank blocks while scrolling**: WebKit ran out of time or memory to draw
  tiles. No number names them; they follow from the three above.

## Check it

Run the same steps after the fix and compare the two reports in the same
conditions (same page, same length of history, same device). Say the numbers
when you report back, not "it feels faster".

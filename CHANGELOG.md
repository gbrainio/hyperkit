# Changelog

Each release is a git tag. Newest first. The commit a tag points at has the
long version. A release sets the same version in `elixir/mix.exs` and
`elixir/package.json`; CI fails when they differ.

## Unreleased

- A deeper link with no `data-shell` starts loading as the finger comes down,
  as a link that says `push` does. A link that says `window` is no longer
  given the system's press-and-hold callout, which had no preview in it.
  `ShellScreen.reconnecting` is gone: nothing drew it, and the page's own UI
  words a reconnect. An `action` message is read for its name alone (#76).

## 0.38

- **0.38.15** Pictures open in a large, centered Quick Look panel on the Mac.
  Resizing the panel still works while browsing a gallery.

- **0.38.14** On Mac, pages can open a local File in Quick Look before
  uploading. File previews use the response length for progress when
  WebKit has no total.

- **0.38.13** Repeated page edits such as live transcripts no longer ask the
  window to lay out unchanged controls on each report.

- **0.38.12** An open drawer in landscape fills the strip beside the camera
  with the page background. Its controls stay in the safe area.

- **0.38.11** A phone drawer fills the screen vertically again. Its bottom
  controls stay visible and the closed drawer stays hidden in landscape.

- **0.38.10** A slow sidebar no longer hides a ready main page. Pages can
  appear while resources finish loading, and a missing first report or a
  failed sheet destination now offers a way to retry.
  A closed drawer no longer covers toolbar buttons on a landscape iPhone.

- **0.38.9** Nothing scrolls under a Mac's toolbar at all: 0.38.8's fade sat
  inside the bar and left rows half-seen beside the window's buttons.
- **0.38.8** The fade under a Mac's toolbar starts at the window's top: 0.38.7
  hid twice the bar's height, cutting off the top of the page.
- **0.38.7** On a Mac, a page that runs under the toolbar (a split's sidebar
  or inspector) fades out under it as it scrolls, as a native list does,
  instead of sitting over the window's buttons.
- **0.38.6** `ShellScreen.reconnecting` is back: an app reads it to look for
  another way to its server when a page's socket drops (0.38.5 had taken it
  out as unread).
- **0.38.5** A tab gone to for the first time on a slow connection shows the
  same indicator while it waits for its page, not the window's blank colour.
- **0.38.4** A page on its way is never a blank. After 0.7 s a screen, sheet
  or popover still waiting for its page shows the platform's indicator, and
  after 6 s a line saying it is still loading.
- **0.38.3** A portrait iPad keeps its sidebar beside the page, and the page
  is as wide as the split leaves it. It had been held to 768 points and
  clipped on both sides.
- **0.38.2** A window's first page is shown once it has drawn, not as it
  loads. A main pane is no longer left empty when its page is the first to
  name a sidebar.
- **0.38.1** On an iPad the user agent says iPad after the build, so a server
  can tell the tablet from a computer.
- **0.38.0** A window has a kind. The app is handed a `ShellWindowRequest`
  (the page, main or page, and the window that asked) where it was handed a
  bare URL.

## 0.37

- **0.37.0** A sidebar pane's items stand in the toolbar over its column. The
  pane's page declares them in its header and is marked `shell-pane-items`,
  so it hides its own copy.

## 0.36

- **0.36.6** A page's `confirm()` and `alert()` show the system's alert on the
  page's window. Before, every `confirm()` was answered no with nothing shown.
- **0.36.5** A link that says `data-shell="window"` opens a window for that
  page alone, with the columns its own page declares.
- **0.36.4** Tapping an `<img>` outside a link or button opens the app's
  viewer on it. Decorative pictures open nothing.
- **0.36.3** Tapping a file to look at on an iPhone or iPad opens the viewer at
  once on the picture the page already drew. The file takes its place when it
  is in.
- **0.36.2** A phone's drawer is told where the main screen is, as a split's
  sidebar is.
- **0.36.1** Dictation that follows the person to another page ticks again on
  an iPhone and an iPad. Its end tone plays only when the person ended it.
- **0.36.0** The bar is the app's on every window, never the page's.
  `widePageChrome` and `pageUnderBar` are gone.

## 0.35

- **0.35.6** An iPad whose pages are their own chrome keeps the bar over a page
  split into columns.
- **0.35.5** A phone's drawer stays in the window when slid away, so iOS no
  longer ends its page first when memory runs short.
- **0.35.4** A screen on view shows its page again. An iPad's split no longer
  leaves its main column white.
- **0.35.3** A pop in a wide Mac window's split shows the screen beneath again.
- **0.35.2** A file to look at shows it is coming, with a ring that fills as
  it arrives.
- **0.35.1** `ShellStackModel.movePlace(in:from:to:)` carries a remembered
  place to another origin.
- **0.35.0** A page can sell through the App Store with
  `window.shellPurchases`. The server verifies the signed transaction.

## 0.34

- **0.34.2** Quick Look's files are the page's web view's own downloads, so
  they carry its cookies and trust.
- **0.34.1** Quick Look fetches a page's files with the screen's own trust in
  its server, so a pinned certificate no longer refuses every file.
- **0.34.0** The page's half adds `shell.js` with `settle()` and
  `openOutside()`. `dictation.js` exports `keepListening`, `saidSince` and
  `sharesMicrophone`.

## 0.33

- **0.33.4** A picture's copies are asked for by width, `?w=480`.
- **0.33.3** A picture's smaller copy is sized by width, its height in
  proportion, as a srcset promises.
- **0.33.2** A title with a mark beside it is centred as one block.
- **0.33.1** The document's scroll view is no longer held at rest. A page that
  fits its window puts itself back.
- **0.33.0** On iPhone and iPad a page that fits its window is held still.

## 0.32

- **0.32.0** A sleeping device cuts the microphone. A phone stays awake while
  it listens.

## 0.31

- **0.31.1** A wide window ignores scrolling, so its inspector no longer
  jumps. A pane is painted behind with its own page's colour.
- **0.31.0** Panes give way to the page, and the bus hears only screens in
  view.

## 0.30

- **0.30.1** A mark is sized as an image on a Mac, so a narrow window's menu
  shows it small.
- **0.30.0** A wide window's page may draw its own title
  (`data-shell-title-drawn`).

## 0.29

- **0.29.1** A wide window's title waits until it knows where it belongs. The
  sidebar's edge is kept across launches.
- **0.29.0** A web popover can have a page of its own (`popovertarget` with
  `data-shell` and `data-shell-href`).

## 0.28

- **0.28.1** A wide window's title leads, over the content it names, and no
  longer jumps on every switch.
- **0.28.0** A page loaded ahead of being shown never takes dictation. The
  tones are heard with AirPods and the ring switch off.

## 0.27

- **0.27.1** A press on `data-shell-feedback` is felt.
- **0.27.0** Pictures open in a viewer that pages, zooms and drags down to
  close. Other files stay in Quick Look.

## 0.26

- **0.26.2** A flick down closes Quick Look on iOS 18 and later.
- **0.26.1** Quick Look opens out of the picture pressed, and a flick sends it
  back.
- **0.26.0** `configuration.trustServer`.

## 0.25

- **0.25.0** A wide window's title is centred over the page's columns when no
  section switch takes the middle.

## 0.24

- **0.24.0** A link that says preview shows its file in Quick Look, with the
  page's other such files beside it.

## 0.23

- **0.23.2** Dictation lives through a passing interruption. A page on an
  iPhone leaves the audio session alone.
- **0.23.1** Dictation is felt and heard on an iPhone.
- **0.23.0** Dictation in a browser can hand the page to the app.

## 0.22

- **0.22.2** A Mac sheet's close button stands in the sheet's bar.
- **0.22.1** Dictation ends itself after three minutes without a word.
- **0.22.0** Extensions: a seam for what the app adds to HTML. Dictation is
  the first.

## 0.21

- **0.21.0** A link can ask for a window of its own
  (`data-shell="window"`). A Mac opens one. Anywhere else it is a sheet.

## 0.20

- **0.20.3** Dictation keeps hearing when the system stops its microphone
  mid-session.
- **0.20.2** Dictation opens a microphone off the main thread.
- **0.20.1** A Mac app that may not open files answers a file button with
  nothing chosen, instead of crashing.
- **0.20.0** Dictation lists the microphones, pins one, and measures each.

## 0.19

- **0.19.4** Dictation never sticks preparing.
- **0.19.3** Dictation comes back to the screen a person returns to.
- **0.19.2** Dictation keeps going through a page load or a brief audio
  interruption.
- **0.19.1** Dictation leaves Bluetooth headphones playing.
- **0.19.0** Dictation follows the person from screen to screen.

## 0.18

- **0.18.2** Dictation never turns AirPods into a telephone.
- **0.18.1** Dictation goes on in the background and through a reload.
- **0.18.0** A page can turn speech into text on the device:
  `window.shellDictation` and `shell:dictation` events.

## 0.17

- **0.17.1** A fit sheet changes height once, when it stands still, and never
  from the keyboard.
- **0.17.0** Performance probes run only where they should and judge frames by
  the right rate.

## 0.16

- **0.16.0** A page can hide the bar while it is on top:
  `<nav data-shell-tabs="hidden">`.

## 0.15

- **0.15.0** A page in a sheet can ask for a sheet only as tall as itself.

## 0.14

- **0.14.0** An Elixir package gives Phoenix apps the server's side of
  Hyperkit.

## 0.13

- **0.13.0** A page can ask the app how its screen performs.

## 0.12

- **0.12.5** A sheet's close stands apart from the page's own action.
- **0.12.4** A page's file input opens the Open panel on a Mac.
- **0.12.3** Opening a phone's drawer puts the keyboard away.
- **0.12.2** A Mac window under the bar has no line across its top.
- **0.12.1** A Mac window whose page runs under the bar keeps no title bar
  line.
- **0.12.0** A Mac's page can run under the window's toolbar.

## 0.11

- **0.11.0** A held link that stands for a file has Open and Share under its
  preview.

## 0.10

- **0.10.0** A held link previews where it goes. A tapped preview opens in the
  screen that was previewed.

## 0.9

- **0.9.0** A link that says download is fetched and handed to the system.

## 0.8

- **0.8.0** A new root loads off screen and is shown once it has drawn.

## 0.7

- **0.7.0** A tab keeps the roots it has shown. An iPad's wide window can be
  the page's own chrome. A sheet there is titled by its header.

## 0.6

- **0.6.1** A title's mark stays beside it.
- **0.6.0** A lone tab draws no bar. A header item can ask for the wide
  toolbar. Sheets and popovers carry the tint.

## 0.5

- **0.5.1** The tab bar folds on a scroll inside the page.
- **0.5.0** A shell can drop the bar WebKit puts above the keyboard.

## 0.4

- **0.4.0** A cold start restores the tab's root and the top screens pushed
  over it. A restored place that no longer answers is dropped.

## 0.3

- **0.3.0** Warm popovers and sheets: a landing pops back to a screen that
  already shows it, and a title that opens a sheet or popover wears a chevron.

## 0.2

- **0.2.0** `configuration.openWindow`, `configuration.authenticate` and
  `ShellStackModel.stop()`. Native chrome takes the page's `accent-color`.

## 0.1

- **0.1.2** The bar holds the tabs a page declares.
- **0.1.1** A screen the stack lets go of is freed.
- **0.1.0** Hyperkit: native chrome for LiveView apps, declared by the server.

---
name: hyperkit-held-links
description: Use when links in a Hyperkit app should preview where they go when pressed and held (rows in a list, a summary line that opens its detail, a picture that opens whole), or when a held link previews the wrong thing, selects text, or opens differently from a tap. Covers which links preview, making a page a good preview, pictures, and what to check.
---

# Links that preview when held

The rule is in `docs/protocol.md` ("Press and hold"). Read it; this is how to
apply it. It needs Hyperkit 0.10.0 or later, on an iPhone or iPad.

## Which links preview

A link that says how it opens (`data-shell="push"`, `"sheet"` or `"popover"`)
previews its page when held. There is nothing to add. Tapping the preview
opens the link as it says, in the screen that was previewed.

So the work is on the server, and it is the work of declaring links:

- Walk the app for things a person would want to glance at without leaving:
  the rows of a list, a line that sums up detail kept on another page, a
  thumbnail. Each should already be a real link to a real page. If one is a
  button with a click handler, make it a link first.
- Give each the presentation it opens with. A link with no `data-shell` is
  not held at all.
- A link that must not preview (it does something, rather than shows
  something) takes `-webkit-touch-callout: none !important` in your CSS.

## Making a page a good preview

The preview is the destination page itself, in a small card with no bar over
it, and it cannot be touched until it is opened.

- The top of the page is the preview. Put what the link promised there, not
  a heading that repeats the bar.
- A page that opens at a place other than its top (one item of a row, the
  end of a conversation) must get there on load at whatever size it is
  given, and stay there when its box changes size. The preview is laid out
  at the window's width and then scaled down, and its web view is moved into
  the real screen when tapped; a page that only places itself once, or that
  loses its place on a resize, shows one thing in the preview and another
  when opened.
- The preview loads when the hold starts. A page that is slow to draw
  previews blank; fix the page, not the preview.

## Pictures

A linked picture previews like any link, with one trap: WebKit reads the
words in a picture, and a hold that lands on them selects that text instead.
Give a picture that is the link `user-select: none` (and
`-webkit-user-select: none`). Leave the picture on the page it opens to
selectable, so its words can still be copied there.

## A link that stands for a file

Under the preview is a short menu. It always has Open, which does what
tapping the preview does. From 0.11.0, a link that stands for a file (a
picture's thumbnail, a row for a document) can add Share:

```html
<a href="/photos/42" data-shell="sheet" data-shell-share="/files/42.jpg">…</a>
```

The file must be of the app's own origin; it is fetched with the page's
session and handed to the system's share sheet, the same way a link that
says `download` is. Name the file itself, not the page that shows it. A link
that does not stand for one file (a row that opens a record) takes no
`data-shell-share`: a Share that shares nothing useful is worse than none.

## What to check

In a simulator a hold is a tap with a duration (about 1.2 seconds).

1. Hold a sheet link: the preview shows the page it opens. Tap the preview:
   the sheet opens on the same content, at the same place, with no reload.
2. Hold a push link: the same, pushed.
3. Hold a link that names a file: Share is under the preview, and picking
   it brings up the share sheet with that file, the preview gone.
4. Hold a link on a screen that opens its links somewhere else (a drawer or
   a sidebar whose links open on the main screen): tapping the preview does
   what a tap on the link does, drawer closed included.
4. Hold and let go (tap outside the preview): nothing opened, and the page
   is as it was. Then tap the same link: it opens as usual.
5. Hold a linked picture on its words and off them.
6. Hold a link with no `data-shell`, and an external one: no preview.
7. Open the pages in a browser: nothing changed there.

Say that the feel of the hold (how hard, how long, the haptic) was not
checked unless a real device was used.

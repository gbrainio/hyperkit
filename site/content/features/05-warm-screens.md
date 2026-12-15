<!-- label: Warm screens -->
# Your web UI, opened at once

A popover or a sheet can be your own web page and still open with no load.
The app keeps that page loaded and connected before anyone asks for it.

## Which address?

In the grocery app, the bar's title is where the delivery goes: "Home". Tap it,
and a list of the customer's addresses drops down under it: Home, Work, Mum's.
That list is an ordinary page of the shop's website, with its own little map
pins and its "Add an address" button.

```html
<header data-shell-chrome="header">
  <a href="/addresses" data-shell="popover" data-shell-warm data-shell-title>Home</a>
</header>
```

`data-shell-warm` is the whole trick. The app loads `/addresses` ahead of
time and keeps it connected, so the tap shows it at once, with nothing to
wait for. On a phone it stays a popover under the title rather than becoming a
sheet.

The addresses page says it is a popover, and choosing Work closes it and
shows the shop for that address in place:

```html
<meta name="shell:present" content="popover">
<a href="/shop?address=work">Work</a>
```

## No second implementation

It is the shop's own page, so it looks and behaves exactly as it does on the
web. There is no native copy in Swift to keep in step, and because its live
connection is up, it is current when it shows: an address added on the
laptop is already in the list on the phone.

## The rules are few

One warm screen per address, shared by every page that asks for it, at most
two, same origin only. It is let go when no page asks for it any more, and
kept ready after it closes. Until it shows, nothing in it can open a browser
or a presentation.

## What it costs

A web view and a live connection for each one, which is why there are two.

## In a browser

The attribute is ignored and the link is a link.

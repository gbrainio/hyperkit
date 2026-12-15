<!-- label: Presentations -->
# Push, sheet, popover, window

A link says how its page opens. There is no route table in the app and no
path configuration to keep in step with the server: the word travels with
the link.

## One trip through the grocery app

A customer taps Citrus in the Shop tab. It slides in from the right, with a
back button, because it goes deeper than the page they were on. Nothing had
to say so:

```html
<a href="/shop/fruit/citrus">Citrus</a>
```

They add oranges and tap Checkout. Checkout is a flow of its own, so it rises
as a sheet over the shop, and every page of the flow says it belongs there:

```html
<a href="/checkout" data-shell="sheet">Checkout</a>
```

In the sheet, they tap the delivery time. A small list of slots opens as a
popover, only as big as it needs to be:

```html
<a href="/checkout/slot" data-shell="popover">Tomorrow, 9 to 10am</a>
```

They pay. The confirmation page does not say `sheet`, so the flow lands there:
the sheet goes away and the confirmation shows in the tab beneath.

## A sheet as tall as its page

The slot picker is three rows long. On a phone it can ask for a sheet only as
tall as itself:

```html
<meta name="shell:sheet" content="fit">
```

## The server can decide before the page renders

A response header says it before anything is drawn, so the sheet never has to
be corrected halfway through its animation:

```
X-Shell-Present: sheet
```

## A window of its own on a Mac

The shop's manager wants the day's packing list open beside everything else.
On a Mac, `window` opens it in a window of its own; on an iPhone or iPad, a
sheet. With `target="_blank"` a browser opens it in a tab:

```html
<a href="/packing-list" data-shell="window" target="_blank">Packing list</a>
```

## Leaving the app

The link to the farm's own website opens outside the app: Safari's in-app
browser on an iPhone or iPad, the browser on a Mac.

## In a browser

Every link is a link. An unknown word loads as an ordinary page, and an older
app treats a word it does not know the same way.

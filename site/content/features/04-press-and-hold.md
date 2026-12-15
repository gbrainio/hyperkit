<!-- label: Previews -->
# Press and hold to preview

On an iPhone or iPad, a link that says how it opens can be pressed and held,
and the system's preview rises with the page it goes to. There is nothing more
to add to the link.

## Which order was that?

In the grocery app, the Orders tab is a list of past deliveries. Each row
already links to its order:

```html
<a href="/orders/1042" data-shell="push">Saturday, 14 items, $62.40</a>
```

Press and hold Saturday's order, and the order itself rises over the list:
what came, what was swapped, what the driver said. Let go, and it drops away;
the list is where it was. Tap the preview, and it opens, in the same screen
the preview used, so it doesn't load twice.

## Share the receipt

Under the preview is a short menu. Every preview has Open. A link that stands
for a file also has Share: the app fetches the file with the customer's own
session and hands it to the system's share sheet, to send it to whoever is
splitting the bill or save it to Files.

```html
<a href="/orders/1042" data-shell="push"
   data-shell-share="/orders/1042/receipt.pdf">Saturday, 14 items, $62.40</a>
```

## A head start on every tap

Even without the hold, the app starts on a pushed page as the finger comes
down, so the screen that slides in already has something to show.

## In a browser

A browser shows its own menu for the link, as it always has.

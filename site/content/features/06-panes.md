<!-- label: Panes -->
# The platform's own split

On a Mac or a wide iPad, the page's sidebar and its trailing column can be the
platform's own: a sidebar the person drags wider and folds away, an inspector
with its own show and hide, and the window's toolbar over all three.

## The shop's back office

The grocery shop runs its day from a Mac. Its orders page has three columns:
today's orders down the left, the order being packed in the middle, and the
customer's notes and history on the right. On the web they are one page. Mark
the two side columns, and give each the address it can be loaded at on its
own:

```html
<aside data-shell-sidebar data-shell-pane="/orders">…today's orders…</aside>
<main>…order 1042, being packed…</main>
<aside data-shell-inspector data-shell-pane="/orders/1042/customer">…notes…</aside>
```

In the app, the list of orders is the Mac's own sidebar, the customer column
is its inspector, and each is a page of its own in a web view of its own.
Clicking an order in the sidebar changes the middle in place; the customer
column follows it. Narrow the window and the customer column gives way first,
then the sidebar, and they come back as it widens.

The page hides its own copies of the columns where the app draws them:

```css
html.shell-panes [data-shell-pane] { display: none; }
```

## The panes talk on the device

A packer photographs a bruised mango and drops the photo on order 1042 in the
sidebar. It goes straight to the middle pane's "Report a problem" form, with
no trip to the server in between:

```js
// In the sidebar: the photo dropped on a row.
shellBus.post("main", "photo", {order: "1042", files})

// In the main pane.
addEventListener("shell:message", e => { /* attach e.detail.detail.files */ })
```

## What it costs

Panes are the one place you pay in your templates: each column has to render
on its own, at its own address, apart from the page beside it. The price is
real and paid once, and a window that is the platform's own is worth it.

## On a phone, and in a browser

Nothing changes. The page lays out its columns itself, as it always has.

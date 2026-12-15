<!-- label: Tabs -->
# Each tab keeps its place

Your navigation is already a list of links. Mark it, and it becomes the
platform's tab bar, where each tab is a navigation stack of its own.

## Shopping, interrupted

Picture a grocery delivery app with four tabs: Shop, Orders, Basket and
Account. Someone is three pages deep in Shop: Fruit, then Citrus, then a bag
of blood oranges. Their phone buzzes, the driver is nearly there, so they tap
Orders to see where the van is.

When they tap Shop again, they are back on the blood oranges, three pages
deep, scrolled where they were. That is the whole feature, and here is all
the markup it takes:

```html
<nav data-shell-tabs>
  <a href="/shop" data-shell-tab="shop" data-shell-icon="basket" aria-current="page">Shop</a>
  <a href="/orders" data-shell-tab="orders" data-shell-icon="shippingbox">Orders</a>
  <a href="/basket" data-shell-tab="basket" data-shell-icon="cart">Basket</a>
  <a href="/account" data-shell-tab="account" data-shell-icon="person">Account</a>
</nav>
```

{{> lanes}}

Each tab is a lane. A lane out of sight lets its live connection go until it
shows again, so the tabs nobody is looking at cost the server little.

## The server decides which tabs there are

The app keeps no list of tabs. They are whatever the `<nav>` says. A shop that
adds a Recipes tab adds a link and deploys; nobody waits on an App Store
review. A tab only some customers have, like Wholesale, is a link only they
are sent.

## The bar gets out of the way

On the checkout page, the Pay button belongs at the bottom of the phone. One
attribute keeps the tabs and hides the bar while that page is on top:

```html
<nav data-shell-tabs="hidden">…</nav>
```

On a phone the bar also folds down to the lit tab while the person scrolls
through a long aisle, and comes back when they scroll up.

## On an iPad or a Mac

The same tabs become the window's section switch, at the top of a wider
window.

## In a browser

The `<nav>` is the `<nav>` it always was.

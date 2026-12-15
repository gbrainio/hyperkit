<!-- label: The bar -->
# Your header becomes the bar

The page already has a header: a title, a picture, a couple of buttons. Mark
it, and the app draws it as the platform's own bar. A tap on each native
button clicks the real one in your page.

<figure class="phone feature-phone"><div class="phone-frame"><img src="/img/app.png" width="828" height="1800" alt="An iPhone app built on Hyperkit: a native bar with a back button, the page's title and its mark, and a gear button, over the web page."></div><figcaption>A real app built on Hyperkit, showing demo data.</figcaption></figure>

## A product, in the bar

Take a grocery delivery app. The page for a bag of blood oranges has a header
with a photo of the fruit, its name, and two buttons: add it to your
favourites, and see what is in season.

```html
<header data-shell-chrome="header">
  <img data-shell-mark src="/products/blood-oranges-thumb.jpg" alt="">
  <h2 data-shell-title>Blood oranges</h2>
  <button data-shell-item="action" data-shell-icon="heart">Favourite</button>
  <a href="/in-season" data-shell="sheet"
     data-shell-item="action" data-shell-icon="leaf">In season</a>
</header>
```

In the app, "Blood oranges" is the bar's title with the photo beside it, and
Favourite and In season are toolbar buttons drawn with the system's heart and
leaf symbols. Tap Favourite, and the shop's own button is clicked, so it saves
to the customer's account exactly as it does on the web. Tap In season, and
that page rises as a sheet.

Hide your own header where the app draws its bar:

```css
.shell-toolbar [data-shell-chrome] { display: none; }
```

## The big title hands over

Further down, the product's name is a large heading above the price. While it
is on screen the bar's title stays blank, and as the customer scrolls down to
the reviews it slides up into the bar, the way Settings does on an iPhone.

```html
<h1 data-shell-heading>Blood oranges</h1>
```

## The title opens a menu

The oranges sit in the Citrus aisle. Make the bar's title a menu of the
aisle, and a tap on it opens a native menu of the neighbours, with a
checkmark on the one in view:

```html
<nav data-shell-menu>
  <a href="/products/blood-oranges" data-shell="inline" aria-current="page">Blood oranges</a>
  <a href="/products/lemons" data-shell="inline">Lemons</a>
  <a href="/products/grapefruit" data-shell="inline">Grapefruit</a>
</nav>
```

The menu is read before the tap, so it opens with no load. Choosing one
replaces the page in place, so back still goes to the aisle.

## A press you can feel

`data-shell-feedback` on the Favourite button gives the system's light tap as it is
pressed: the iPhone's haptic, a Mac's trackpad. Keep it for the presses that
change something.

## In a browser

Every one of these attributes is ignored. The header is the header it always
was, and the nav is a list of links.

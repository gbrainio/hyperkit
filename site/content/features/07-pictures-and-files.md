<!-- label: Pictures and files -->
# Pictures, files and the camera

Pictures open in the system's viewer, files are saved the way the platform
saves them, and a file input offers the camera. None of it is declared.

## Look closer

On a product page in the grocery app, the photos of a cheese are ordinary
`<img>` tags. Tap one, and the system's viewer opens out of it, with the
page's other photos in a row to swipe through. Flick down and it goes back.

```html
<img src="/products/comte-480.jpg"
     srcset="/products/comte-480.jpg 480w, /products/comte-2400.jpg 2400w"
     sizes="160px" alt="A wedge of Comté">
```

The viewer opens at once on the picture the page already loaded, then swaps
in the largest one in `srcset` as it arrives, at the same place and zoom. A
picture that is only decoration says so as HTML does, with `alt=""`, and
opens nothing.

A link to a PDF opens the same way. The cheese's allergen sheet is just a
link:

```html
<a href="/products/comte/allergens.pdf">Allergens</a>
```

## Keep a copy

The monthly invoice is a link that says `download`. The app fetches it with
the customer's own session and hands it to the system: the share sheet on an
iPhone or iPad, a save panel on a Mac.

```html
<a href="/invoices/2026-11.pdf" download>November invoice</a>
```

## Send a photo

The mango arrived bruised. The "Report a problem" form has a file input, and
on an iPhone that offers the photo library, the camera and Files, as Safari
does. On a Mac it is the Open panel.

```html
<input type="file" name="photos" accept="image/*" multiple>
```

## In a browser

Pictures are pictures, links are links, and the file input is the browser's.
The app adds nothing a browser has to know about.

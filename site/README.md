# The Hyperkit site

    npm ci
    npm run build     # writes _site/
    npm run serve     # and serves it at http://localhost:4400/

`build.mjs` writes:

- `/`, `/how-it-works/` and `/start/`, from `templates/index.html`,
  `how.html` and `start.html` (`PAGES` in `build.mjs`). The diagrams in
  `templates/diagrams/` are drawn inline (`{{> transports}}`), in the page's
  own colours, so they follow light and dark.
- The docs, from the repository's `README.md`, `docs/*.md` and `LICENSE`,
  rendered into `templates/doc.html`. The markdown stays the source: edit
  the file, not the page. A link between rendered files becomes a link
  between pages; any other relative link goes to the file on GitHub. Add a
  page by adding its file to `DOCS` in `build.mjs`.
- `/about/`, from `content/about.md`, and an article for every file in
  `content/articles/`, rendered into `templates/article.html`, with
  `/articles/` listing them newest first. To publish an article, add
  `content/articles/YYYY-MM-DD-its-address.md`: its first heading is its
  title, its first paragraph its lede, and the date and address come from
  the file name.

Every page is framed by `templates/layout.html`, which carries the bar,
the foot and the page's share card. The site names no company and no app:
it shows an app built on Hyperkit and leaves it at that.

## Share cards

Each page has a card, `.og-card` in the layout: the page's own title and
opening, the mark, a label, and the app in its phone. It is hidden on the page.
[OpenGraph+](https://opengraphplus.com) adds `data-ogplus` to `<html>` while
it captures a page, and the stylesheet then shows the card alone, so the
capture is the card. Never put `data-ogplus` in the markup: the card would
cover the page for every reader.

- With `OGPLUS_ID` set (a repository variable in CI), every page's
  `og:image` is OpenGraph+'s capture of that page:
  `https://<id>.ogplus.net/<path>`. Get the id with
  `ogplus site create hyperkit.app` once signed in.
- Without it, the build draws each card itself with Chrome, at OpenGraph+'s
  800 x 418 at 1.5x, into `_site/og/`, so a page never shares as a bare link.

To see a card on its page, open it and run
`document.documentElement.setAttribute('data-ogplus', '')` in the console.

It is set in Libre Franklin (self-hosted, SIL OFL, `static/fonts/OFL.txt`)
on paper and ink, with the 4px grid shown as the ground, mono for every
label, numbered sections, and one hue of its own (clay, in its own four
weights only). The screenshot (`static/img/app.png`) is an iPhone app built
on Hyperkit, showing demo data. The laser horse on the home page's code
window is a salute to htmx; it stands on the window's edge by its hooves.

## Not covered by the MIT license

The app screenshot (`static/img/app.png`) is used here with permission and is
not licensed for reuse. Libre Franklin is under the SIL Open Font
License. Everything else here is MIT, like the code.

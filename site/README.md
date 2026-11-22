# The Hyperkit site

    npm ci
    npm run build     # writes _site/
    npm run serve     # and serves it at http://localhost:4400/hyperkit/

`build.mjs` writes four pages:

- `/`, from `templates/index.html`, with the three diagrams in
  `templates/diagrams/` drawn inline (`{{> transports}}`), in the page's own
  colours, so they follow light and dark.
- `/docs/`, `/docs/interfaces/` and `/license/`, from the repository's
  `README.md`, `docs/interfaces.md` and `LICENSE`, rendered into
  `templates/doc.html`. The markdown stays the source: edit the file, not
  the page. A link between rendered files becomes a link between pages;
  any other relative link goes to the file on GitHub. Add a page by adding
  its file to `DOCS` in `build.mjs`.

Every page is framed by `templates/layout.html`, which carries the links
back to gbrain.io (the bar, the "Made by GBrain" section, the foot) and the
page's share card.

## Share cards

Each page has a card, `.og-card` in the layout: the page's own title and
opening, the mark, a label, and the robot. It is hidden on the page.
[OpenGraph+](https://opengraphplus.com) adds `data-ogplus` to `<html>` while
it captures a page, and the stylesheet then shows the card alone, so the
capture is the card. Never put `data-ogplus` in the markup: the card would
cover the page for every reader.

- With `OGPLUS_ID` set (a repository variable in CI), every page's
  `og:image` is OpenGraph+'s capture of that page:
  `https://<id>.ogplus.net/hyperkit/<path>`. Get the id with
  `ogplus site create gbrainio.github.io` once signed in.
- Without it, the build draws each card itself with Chrome, at OpenGraph+'s
  800 x 418 at 1.5x, into `_site/og/`, so a page never shares as a bare link.

To see a card on its page, open it and run
`document.documentElement.setAttribute('data-ogplus', '')` in the console.

It wears GBrain's open-source dress (GBrain's `docs/brand.md`, "Open
source"): Libre Franklin (self-hosted, SIL OFL, `static/fonts/OFL.txt`),
GBrain's paper and ink, the 4px grid shown as the ground, mono for every
label, numbered sections, and one hue of its own (clay, in its own four
weights only). The screenshot is the GBrain iPhone app showing demo data.
A robot stands on a window by its measured seat line; move it and keep the
seat.

## Not covered by the MIT license

The GBrain name and wordmark (`static/img/gbrain-wordmark.svg`) and the robot
picture (`static/img/robot-typing.webp`) are GBrain's, used here with permission,
and are not licensed for reuse. Libre Franklin is under the SIL Open Font
License. Everything else here is MIT, like the code.

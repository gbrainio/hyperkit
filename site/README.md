# The Hyperkit site

One static page: `index.html`, `style.css`, and the files in `img/` and
`fonts/`. No build step and no JavaScript beyond the copy button. Open
`index.html` in a browser to see it; `.github/workflows/pages.yml`
publishes this folder to GitHub Pages on a push to main.

It wears GBrain's open-source dress: Libre Franklin (self-hosted, SIL OFL,
`fonts/OFL.txt`), GBrain's paper and ink, the 4px grid shown as the ground,
mono for every label, numbered sections, and one hue of its own
(terracotta, in its own shades only).

The share card, `img/og.png`, is drawn from `og-source.html`:

    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new \
      --hide-scrollbars --window-size=1200,630 --virtual-time-budget=4000 \
      --allow-file-access-from-files --screenshot="$PWD/img/og.png" \
      "file://$PWD/og-source.html"

The screenshot is the GBrain iPhone app showing demo data. The robot
stands on the code window by its measured seat line (68% of the way down
its picture); move it and keep the seat.

## Not covered by the MIT license

The GBrain name and wordmark (`img/gbrain-wordmark.svg`) and the robot
picture (`img/robot-typing.webp`) are GBrain's, used here with permission,
and are not licensed for reuse. Libre Franklin is under the SIL Open Font
License. Everything else here is MIT, like the code.

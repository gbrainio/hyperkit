---
name: hyperkit-adopt
description: Use when putting Hyperkit in front of an existing server-rendered web app (Phoenix LiveView, Rails, Laravel, plain HTML) to make native iPhone, iPad and Mac apps. Gives the order of work and the traps two real adoptions hit.
---

# Adopting Hyperkit

Read `README.md` and `docs/protocol.md` first. They are the contract; this is
the order of work. Stop after each step and show the person what changed.

## 1. Survey before marking anything up

Find and write down:

- The framework, and how pages change: full loads, LiveView, Turbo, Livewire,
  Inertia. Anything but LiveView needs the small adapter in protocol section 5.
- Where the main navigation and the page header are rendered (one layout, or
  several).
- How people sign in. Do not touch sessions or cookies without asking.
- The shape of the app. This decides the next step:
  - **Several peer sections** (Inbox, Calendar, Settings): a tab bar.
  - **A home screen and one main kind of thing** (agents, projects, documents):
    often no tab bar. The title of each page opens a switcher instead, as a
    warm popover (see the `hyperkit-warm-screens` skill) or a native menu
    (`data-shell-menu`). A tab bar with one real tab is worse than none.

## 2. Mark up what is already rendered

No new pages. Attributes on the markup you have:

- Tabs, if any: `data-shell-tabs` on the nav, `data-shell-tab` and
  `data-shell-icon` on its links, `aria-current="page"` on the lit one. Three
  to five tabs.
- The header: `data-shell-chrome="header"`, its title `data-shell-title`, its
  line `data-shell-subtitle`, its buttons `data-shell-item="<role>"`.
- The person's own tab, if there is one: `data-shell-account`.

## 3. Hide what the app drew, and only that

```css
[data-shell-drawn~="tabs"] nav[data-shell-tabs],
[data-shell-drawn~="title"] [data-shell-chrome="header"] [data-shell-title],
[data-shell-drawn~="back"] .web-back,
[data-shell-drawn~="add"] .web-add { display: none; }
body { padding-bottom: var(--shell-inset-bottom, 0px); }
```

The app sets `data-shell-drawn` on `<html>` to the roles it put on screen for
that page (protocol, "What the app drew"). Hide each control of your own by
its role, never by `shell-native` or `shell-toolbar` alone: those say the
window's width, for layout, not what was drawn. A whole header hidden under
`shell-native` took its gear and its plus with it wherever the app drew no
item for them.

**Trap:** an item the toolbar had no room for is not drawn (protocol, "The
toolbar's budget") and not listed: rank items with `data-shell-priority` and
keep the web copy of each one hidden only by its own role.

**Trap:** a nav that exists only for the app (a menu nav, a switcher list) must
not show in a browser. Hide it by default and show it only where it belongs;
open the page in a browser to check.

## 4. Declare presentations

- A link's own `data-shell` beats the response header, which beats the page's
  meta. **Trap:** a link that says `push` pushes even if the page it opens says
  `sheet`. Put the word where the decision is.
- Every page of a sheet flow declares `sheet`, including its first. The page
  the flow ends on (the landing) does not, and that is how the sheet knows to
  close. **Trap:** a landing that declares `sheet` leaves the sheet open on it.
- A landing loads in place on the screen beneath. A landing that declares
  `push` is pushed only when it lies beneath that screen's page; beside it
  (`/items/9` to `/items/2`) it loads in place, so the stack does not grow.
- Same-origin `target="_blank"` pushes; another origin goes outside.
- A short page in a sheet (a menu of a few rows) can say
  `<meta name="shell:sheet" content="fit">` for a sheet as tall as itself.
  **Trap:** a body sized by the window (`min-height: 100vh`, `h-full`,
  `min-h-screen`) is as tall as the sheet, so the sheet never shrinks. Size
  that page's body by its content.

## 5. Colour

- `accent-color` on `:root` tints the native chrome. Set it, with a dark value
  under `prefers-color-scheme: dark`.
- `<meta name="theme-color">`, with light and dark `media` variants, paints the
  window before the first page on the next launch. Without it a dark-mode
  launch is the system background until the page paints.

## 6. The Xcode project

- iOS 26 and macOS 26, SwiftUI, depending on Hyperkit from the version the
  README names. Use the app code in the README.
- Set the origin, `userAgentProduct`, `build`, and `openExternally` per
  platform. No routes, paths or URLs in Swift beyond the origin.
- XcodeGen works well for a project an agent writes. If CI builds from the
  repository (Xcode Cloud does), commit the generated `.xcodeproj` too, or
  generate it in a post-clone script. See `hyperkit-ship`.

## 7. Check it

Use the `hyperkit-verify` skill: the walk of protocol section 9 in a simulator,
then the same pages in a browser at phone and desktop widths. Nothing on the
web may change.

## Rules that do not bend

- The server declares, the app renders. No route table in Swift.
- Every declaration is harmless in a browser. If a change alters what the web
  shows, undo it.
- If the docs and the package disagree, stop and say so; do not work around it.

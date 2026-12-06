---
name: hyperkit-warm-screens
description: Use when a Hyperkit app needs a popover, menu or sheet (a switcher, an account menu, a composer) that is the app's own web page yet opens at once. Covers when to use a warm screen, the markup on both pages, and what to check.
---

# Warm screens

The idea and its rules are in `README.md` ("Warm screens") and
`docs/protocol.md` ("Keeping a destination ready"). Read those; this is how to
apply it.

## When to use one

- The thing should look and behave exactly like the web UI (its icons, groups,
  animation), so a native copy would be a second implementation to keep in step.
- It is opened often, from many pages, and waiting for it to load is felt: a
  switcher under the title is the usual case.

Use the native menu (`data-shell-menu`) instead when a plain list of links is
enough and the platform's own menu look is wanted. Use a cold popover or sheet
(no `data-shell-warm`) for something opened rarely.

## The markup

On every page that opens it, the link says how it opens and asks to be kept
warm. For the switcher, the link is the header's title:

```html
<header data-shell-chrome="header">
  <a href="/agents" data-shell="popover" data-shell-warm data-shell-title>Ada</a>
</header>
```

On the warm page itself, declare the presentation, so a link out of it is
taken as the landing:

```html
<meta name="shell:present" content="popover">
<a href="/agents/2">Grace</a>
```

- **Use one address everywhere.** Every page should point at the same URL
  (`/agents`, not `/agents?from=7`). One address is one warm screen, shared by
  every page; a different address per page is a new web view per page, and the
  cap is two.
- Mark the present item inside the warm page from its own state (for
  LiveView, keep it live so it updates), not from a query string.
- Links inside it are ordinary. A link to a page that does not declare
  `popover` closes the popover and loads in place on the screen beneath. If
  the landing page declares `push`, it is pushed only when it lies beneath the
  page under it.

## Check

In a simulator, after the first page has loaded:

1. Tap the title. The popover is there at once, under the title, with no
   spinner. On a phone it stays a popover, sized to its page.
2. Change something the warm page shows (in another window or tab) and open it
   again: it is current, because its connection stayed up.
3. Choose another item. The popover closes, the screen beneath shows it, and
   there is no new back button: the stack did not grow.
4. Open it from a pushed page: the same screen, still instant.
5. Background and foreground the app, then open it: still current.

In a browser, the title is just a link to the warm page, which works as a page.

## The cost

Each warm screen is a web view and a live connection held open (server
memory per connection for LiveView). At most two are kept, and one is dropped
when no page on the stack asks for it. Do not mark everything warm.

## Not there yet

On a wide window the warm screen is the same popover under the title. Showing
it as the window's leading column is not built.

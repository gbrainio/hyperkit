# Working on Hyperkit

Hyperkit is a contract between a server and an app. Other people's servers
speak it, and apps already installed keep the build they have, so a change
here reaches code you cannot see or update.

## Before you change anything

Read `docs/protocol.md` (what a server says) and `docs/interfaces.md` (what
LiveView's runtime and WebKit each fire). The protocol page is the contract.

## Rules

- **A name on the wire is forever.** An attribute, a meta name, a header, a
  window event, a class the app puts on `<html>`, a presentation value: never
  rename or remove one. Add a new one and keep reading the old.
- **Unread here is not unused.** Apps read the public Swift API from code this
  repository never sees. "Nothing in Hyperkit reads it" is no reason to remove
  a public property, event or parameter: 0.38.5 took out
  `ShellScreen.reconnecting` as unread, and an app that read it to find another
  way to its server stopped building. Removing or renaming one is a breaking
  change: ask the owner first, and say it in the CHANGELOG.
- **Unknown is inert.** A value the app does not know loads as an ordinary
  page. An attribute a browser does not know does nothing. Any change keeps
  both true.
- **The app never routes.** No URL is built in Swift beyond the origin. The
  app opens links the server sent.
- **One resolver.** Every declared behaviour is an input to
  `ShellStackModel`. No behaviour lives in a callback beside it.
- **Nothing server-specific gets added.** No selector, id or attribute that
  only one app or one framework has. Section 8 of the protocol lists the ones
  already there; shrink that list, do not grow it.

- **One way to open a link.** A tap, a tapped preview, a response header:
  whatever opens a link goes through the same code as a tap on the screen it
  was on, so a screen that opens its links elsewhere (a drawer) still does.
- **A web view is laid out only at a real size.** Screens trade web views
  (warm, kept, previewed). A view that hosts one sets its frame only when it
  owns it and has a size; a pass at zero loses the page's place.
- **Nothing from the app that found it.** This repository is public. No
  product or company name, bundle or team id, address, path or screenshot of
  the app a fix came from goes in code, tests, docs, commits or pull requests.

## What a fault teaches

When a fault took more than one attempt to find, write what would have found
it sooner into `skills/` before the work is done: a new skill if it is a kind
of work, a line in an existing one if it is a trap. Skills say what to do and
check; they point at the protocol rather than repeat it.

## A change is done when

1. `swift test` passes, with a contract test for what you added or changed
   in `Tests/HyperkitTests/ContractTests.swift`.
2. `docs/protocol.md` says it, including what a browser and an old app do
   with it.
3. `README.md`, `PROMPT.md` and the skills still tell the truth.
4. It was walked in an app on a simulator, from each kind of screen it can
   happen on (a root, a pushed screen, a sheet, a drawer), not only tested.
5. `cd site && npm ci && node build.mjs` builds.
6. `CHANGELOG.md` has an entry for it, under the version it ships in: one or
   two plain sentences that say what changed for a server or an app.

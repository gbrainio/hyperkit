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

## A change is done when

1. `swift test` passes, with a contract test for what you added or changed
   in `Tests/HyperkitTests/ContractTests.swift`.
2. `docs/protocol.md` says it, including what a browser and an old app do
   with it.
3. `README.md` and `PROMPT.md` still tell the truth.
4. `cd site && npm ci && node build.mjs` builds.

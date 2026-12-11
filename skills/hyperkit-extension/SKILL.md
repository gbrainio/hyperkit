---
name: hyperkit-extension
description: Use when adding or changing a Hyperkit extension (something the app adds to HTML, like dictation): its native half, the window object and events on the wire, and the page's module. Covers the parts, where each lives, and the traps dictation found the hard way.
---

# Extensions

What an extension is, and its four parts, are in `docs/extensions.md`.
Dictation (`Sources/Hyperkit/Extensions/Dictation/`, protocol "Dictation",
`elixir/priv/static/dictation.js`) is the worked example: read it before
writing a new one.

## Order of work

1. Write the protocol section first: the object's methods, each event's
   `type` and fields, what a browser and an older app see. The names are
   forever; get them right on paper.
2. The native half, conforming to `ShellExtension`, in
   `Sources/Hyperkit/Extensions/<Name>/`, added to `ShellExtensions.builtIn`.
   `available(in:)` reads a declaration the app already makes (an Info.plist
   key, an entitlement). Never a configuration flag.
3. The contract test: the object is there where the app can offer it and not
   where it cannot; each request gets its answer; events reach the page that
   should hear them.
4. The page's module in `elixir/priv/static/`, exported from
   `elixir/package.json`. No app's names in it: an app's own behaviour comes
   in through options and hooks.
5. A TestFlight build, walked on a device (`hyperkit-ship`). Hardware is not
   in the simulator.

## Traps dictation found

- **The device is the app's, not the screen's.** There is one microphone. A
  session belongs to the app (a static), follows the person between screens,
  and a page takes it (`claim`). The page that had it is told (`handoff`) and
  keeps what it got. Tying it to a screen ended it whenever the person moved.
- **Answer the page that asked.** A screen's instance has two pages in mind:
  its own, and the one the app-wide session is talking to. A reply to a
  request goes to the screen's own page; events of the session go to its
  current page. Mixing them up left one page waiting forever.
- **A page loaded ahead of time is not the page in front.** The stack loads
  pages nobody sees yet (a finger-down head start, a held link's preview, a
  warm screen). Such a screen is `offstage`: its extension messages wait until
  it is shown. Before that, a finger on a drawer row loaded a hidden copy of
  the agent's page that claimed dictation, and the page shown never lit.
- **Tell a screen when it is back.** A root kept from before, or a pushed
  screen popped back to, comes back with no load. `shown()` is the only
  signal it has to pick something up.
- **Never touch hardware on the main thread.** Opening an input (an iPhone
  microphone over Continuity, a display's microphone) took seconds and the
  Mac app beach-balled. Open and close devices on a queue of the extension's
  own, and say so on the wire while it happens (`connecting`).
- **Assume it dies quietly.** The system can stop an audio engine without a
  word: a route change, another app, or a page's own sound reconfiguring the
  app's audio session. The UI then says listening while nothing is heard.
  Keep a watchdog on what should keep arriving (buffers), reopen when it
  stops, retry a few times, and log why with `Logger` (subsystem Hyperkit).
- **A page's sound shares the app's audio session on iOS.** A chime played
  through Web Audio mid-session can move the session to playing only. Play
  nothing from the page while a device records on a phone.
- **Lease what is opened for show.** Meters on every microphone stay open only
  while the page keeps asking (`meter()` lasts 8 seconds): a page that goes
  away without saying so must not leave microphones open.
- **Do not open a device only to look at it when that changes it.** Opening
  AirPods' microphone turns them into a telephone and cuts their music;
  opening an iPhone's over Continuity wakes it. Measure those only while in use.
- **Ask the slow question rarely.** Every page asking "is a session running"
  on a timer, across a Mac app's windows, starved the speech framework and
  froze the app. Answer at once from what is known while a session runs, and
  have pages ask on focus and on a press, never on a clock.
- **Hold events while the app is away.** A suspended page cannot hear. Keep
  what it must not miss (state, errors, the end, the newest transcript) and
  hand it over when it is back; drop what only animates (levels).
- **Never show a fault for a pause.** Silence while listening is not an
  error: show it by calming the UI, not with words.
- **Stop is a promise.** A stop whose end never comes back (the session went
  to another page) must still let go after a moment, or the control is dead.

## Traps purchases found

- **`id` on the wire is the request's.** An answer carries the request's
  `id` back, so what the answer is about (a product, a purchase) goes under a
  name of its own (`purchase: {id, ...}`), never beside it.
- **Hand over, then let go.** What the system wants acknowledged (a
  transaction finished) is acknowledged only after the page took it. A page
  that went while the system's sheet was up took nothing; the system offers
  it again.
- **A seam where the system cannot be played.** The App Store is not in a
  test: the extension talks to a protocol (`ShellStorefront`), and the
  contract tests answer for it.

## Check before calling it done

- `swift test`, with the contract test for what changed.
- `docs/protocol.md` says it, including what a browser and an older app do.
- The page's module works in a plain page with only its own stylesheet.
- Walked on an iPhone and a Mac from a root, a pushed screen, a sheet, and
  with the app put away and brought back.

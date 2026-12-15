# About Hyperkit

A hypermedia app in a native frame was a good idea that never got good
enough. Hyperkit is a second, much more thorough try at it, made with the
tools we have now.

## The idea was right

Turbo showed that a server-rendered app could ship to the App Store and feel
close to native. The pages stayed HTML. A new screen shipped with a deploy,
not a review. One team kept one app in one language, and the phone was
another place it ran. Products people use every day still run that way.

None of that has stopped being true. If anything it matters more now.

## Then it stopped short

The pieces kept their own names, and the names kept changing. Turbolinks
became Turbo Drive, beside Frames and Streams. Turbo iOS and Turbo Android
became Turbo Native, then Hotwire Native. Strada became Bridge Components.
Stimulus sat beside all of it. Each was a part; none was the whole thing, and
nothing wrote down how the parts were meant to meet.

The app grew a second router. A path configuration file of URL patterns
decides how each screen is presented, and it has to be kept in step with
the server's routes by hand.

A native button cost native code. Each bridge component is a Stimulus
controller, a Swift class and a Kotlin class, for one button.

The documentation described the pieces, not the contract between them. What
a server could rely on was whatever the library did that release.

This is not a complaint about the people who built it. They made something
good and gave it away. It is a description of how far it got.

## Why now

AI tools write code fast. One response to that is to give up on hypermedia:
let the agent write a SwiftUI app and a Kotlin app and a web app, and keep
the three in step.

We think that is backwards. An agent does its best work with one source of
truth and a small contract that is written down. A page in a browser is
something it can read, run and check. Three clients that must agree are
three places for it to be wrong.

So the leverage goes the other way. The tools that make it tempting to drop
hypermedia also make it possible to finish it: to write the contract out in
full, test every line of it, and carry it through to every corner of the
platform that the earlier tools left for later.

## What finishing it means here

**One name.** Hyperkit is the app's frame, the protocol it speaks, the
Elixir helpers and the agent skills. There is no second product to learn.

**One contract, written first.** [The protocol](../../docs/protocol.md) is
the contract: every attribute, meta tag, header and window event, what the
app does with it, and what a browser and an older app do with it. A name on
the wire is never renamed or removed. Each behaviour has a contract test in
the repository.

**The page declares. The app never routes.** There is no path
configuration. A link, a response header or the page itself says how it is
shown, and a browser ignores all of it, so the same page works in Safari.

**Native chrome without native code.** Tab bars with a stack per tab,
pushes, sheets, popovers, toolbar buttons, large titles, a sidebar and an
inspector on a Mac and a wide iPad, and windows of their own on a Mac. All
of it comes from attributes the server already renders.

**What a browser cannot do, added to HTML.** Dictation turns speech into
text with the device's own models, into any text box, and the words never
leave the device. A page looks for it the way it looks for a browser
feature, and a browser simply has none.

**Made to be adopted by an agent.** [A prompt](https://github.com/hyperkitapp/hyperkit/blob/main/PROMPT.md)
takes an existing web app to a running app. Skills teach an agent to adopt
it, verify it and debug it, and a server can check itself against the
protocol.

## Your own browser, for your own site

Another way to see it: a Hyperkit app is a web browser you build for one
website, yours. A browser's chrome is the same for every site it shows, so it
can never know that your nav is a tab bar or your header is a toolbar. Yours
can, because your site tells it. Everything else a browser gives you stays:
links, forms, the back button, a deploy that every customer has at once.

## When it fits, and when it does not

It fits networked apps: the kind whose data lives on a server and changes
all the time, that people use on the web, on their phone and at their desk.
Ordering groceries, booking a table, running a team's work, a shop's back
office. Most of what such an app does is show what is on the server and
change it, and hypermedia is very good at exactly that.

It does not fit an app that lives only on the device. A calculator, a camera,
a photo editor that works offline: there is no server to render anything, and
wrapping one in a web view only adds a network where none was needed. Nor a
3D game. A multiplayer game's lobby, store and leaderboards might be
hypermedia; the game itself is not.

If you are building for one platform only, and the app is mostly drawing
rather than data, write it natively. Hyperkit is for the many apps that are
mostly data, and that have to be everywhere.

## What it is not yet

It is Apple only: iPhone, iPad and the Mac, on iOS 26 and macOS 26. There
is no Android app.

It is early. The API will move, though the names on the wire will not.

It was written against Phoenix LiveView first. Rails, Laravel and any other
server speak the same protocol, with fewer helpers so far.

It is a small project with a small community. [Issues and pull
requests](https://github.com/hyperkitapp/hyperkit/issues) are how that
changes.

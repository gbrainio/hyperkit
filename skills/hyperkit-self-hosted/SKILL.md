---
name: hyperkit-self-hosted
description: Use when a Hyperkit app has no fixed origin because each person runs their own server and types its address (a self-hosted tool on a LAN, a tailnet, or the internet). Covers asking for the address, changing it, plain http, HTTP authentication, and App Review.
---

# A server whose address the person types

Hyperkit takes its origin when a `ShellStackModel` is made. A self-hosted app
asks for that origin first and makes the model after.

## Asking for the address

- Ask natively, in SwiftUI, before any web view exists: one text field, a
  Connect button, an error line. This is the app's own screen; nothing in
  Hyperkit draws it.
- Normalise what was typed: add `https://` if no scheme was given, drop a
  trailing path. Keep scheme, host and port: that is the origin.
- Before saving, fetch the address once (a `HEAD` or `GET /`) to say
  "can't reach it" here rather than inside a web view.
- Store the origin (`UserDefaults` is fine; it is not a secret).

## Changing it

Use `stop()` on the current model and make a new `ShellStackModel` for the new
origin, then `start()` it. A stopped model is done; do not restart it.
Cookies stay in the shared store, so a person going back to an earlier server
is still signed in there. The theme colour is remembered per origin; the saved
place is one, and a model for another origin ignores it and starts at that
origin's root.

## Plain http on a LAN or tailnet

App Transport Security blocks plain http by default. Check Apple's
"Preventing Insecure Network Connections" for the current keys under
`NSAppTransportSecurity`; the ones that apply here:

- `NSAllowsLocalNetworking` for local names (`.local`, unqualified hosts).
- `NSAllowsArbitraryLoadsInWebContent` for web views loading http from any
  host (a tailnet's full domain name is not "local").
- `NSExceptionDomains` when the domain is known in advance.

On iOS, reaching a device on the local network also asks the person for
permission: add `NSLocalNetworkUsageDescription` with a plain reason. Prefer
https wherever the server can have a certificate.

## A server behind HTTP authentication

Set `configuration.authenticate` (see README). It is asked only for Basic and
Digest challenges from the origin. Answer from `URLCredentialStorage` when a
credential is saved; otherwise show a native sign-in, save the credential, and
answer with it. Return `.performDefaultHandling` to decline. Never send a
credential to another host.

## App Review

- Review needs a server to connect to. Give a reachable demo address, and a
  test account if it signs in, in the review notes.
- Say what the app is for without the server: an app that is only a web view
  of a site is turned down; one that is a client for software people run
  themselves should say so in its description and notes.
- If the app asks for local network access, the reason must match what it
  does.
- Plain-http exceptions may draw a question; be ready to explain that the
  person chooses the server.

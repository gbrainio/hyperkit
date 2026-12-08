---
name: hyperkit-self-hosted
description: Use when a Hyperkit app has no fixed origin because each person runs their own server and types its address (a self-hosted tool on a LAN, a tailnet, or the internet). Covers asking for the address, changing it, plain http, HTTP authentication, a self-signed certificate known by its key, and App Review.
---

# A server whose address the person types

Hyperkit takes its origin when a `ShellStackModel` is made. A self-hosted app
asks for that origin first and makes the model after.

## Asking for the address

- Ask natively, in SwiftUI, before any web view exists: one text field, a
  Connect button, an error line. This is the app's own screen; nothing in
  Hyperkit draws it.
- Normalise what was typed: add a scheme if none was given, drop a trailing
  path. Keep scheme, host and port: that is the origin.
- Before saving, fetch the address once (a `HEAD` or `GET /`) to say
  "can't reach it" here rather than inside a web view. Any HTTP answer
  counts, a sign-in challenge too.
- The scheme is the part people get wrong. If the address does not answer
  over https, ask the same host and port over http, and keep the one that
  answers: a server on a LAN or a tailnet is usually plain http, and a
  browser's address bar hides which one was used.
- Store the origin (`UserDefaults` is fine; it is not a secret).

## When the stored address does not answer

A person who typed the address wrong, or whose server moved, must be able to
fix it where they see the failure. Hyperkit's own card for an unreachable
origin has one button, to try again; it is right for a page that was showing
and lost its network, and wrong for a server that has never answered.

Watch the model's root screen (`ShellScreen` is an `ObservableObject`): when
`loadFailure` is `.unreachable` or `.timedOut` and `state` is still nil,
nothing has ever loaded. Show the address screen over the stack, with the
address in the field, the reason said, and Connect. On Connect:

- The same origin answers now: call `retry()` on the root screen.
- Another origin: stop the model and make a new one, as below.

Leave the stack beneath it. It retries on its own when the network returns,
and the address screen goes away when the failure clears.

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

## A server with a certificate of its own

A self-hosted server on a LAN or a tailnet often has no certificate from an
authority. Give it its own long-lived key and a self-signed certificate, and
let the app know it by the key's pin (the SHA-256 of the certificate's
SubjectPublicKeyInfo), handed over in a link or QR code the person opens on
the device. Set `configuration.trustServer` to compare the leaf's pin with the
one kept for the origin; return nil when none is kept so a real certificate
still works. `SecKeyCopyExternalRepresentation` gives the bare EC point, not
the SPKI: put the curve's DER header in front before hashing, and check the
result against the server's own printed pin. A mismatch is a refusal, never a
"continue anyway". Keep the pin where a page cannot change it, and check it in
the app's own address probe too (a `URLSession` delegate), or the probe calls
a pinned server unreachable.

## App Review

- Review needs a server to connect to. Give a reachable demo address, and a
  test account if it signs in, in the review notes.
- A demo server kept for review can be one of its own: no real data, no
  credentials for any other service, stopped when idle and started by the
  first request (say in the notes that the first connection takes a few
  seconds), and reset on each start. Give it a long random host name, keep
  that name out of any public repository, and prefer a host under the
  provider's wildcard certificate: a certificate issued for the name itself
  is published in certificate transparency logs.
- Say what the app is for without the server: an app that is only a web view
  of a site is turned down; one that is a client for software people run
  themselves should say so in its description and notes.
- If the app asks for local network access, the reason must match what it
  does.
- Plain-http exceptions may draw a question; be ready to explain that the
  person chooses the server.

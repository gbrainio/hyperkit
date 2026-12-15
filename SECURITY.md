# Security

## Report a vulnerability

Report it privately. On the repository, open the Security tab and choose
"Report a vulnerability". This uses GitHub's private vulnerability reporting,
so only the maintainers see it.

Do not open a public issue or pull request for it.

Say what you found, which version, and how to reproduce it. We will reply,
fix it, and credit you if you want.

## In scope

- **The bridge.** The `shell` message handler and the events the app sends
  into a page. A page that should not reach the bridge, or a message that
  makes the app do more than the protocol says.
- **Origin trust.** The app trusts one origin. A page from another origin
  that is treated as the server's, a link that leaves the origin but opens in
  the app, or `configuration.trustServer` and `configuration.authenticate`
  answering for the wrong host.
- **Cookies.** The shared cookie store, and downloads, previews and Quick
  Look files that carry cookies somewhere they should not go.

## Out of scope

- Bugs in the server an app points at.
- Bugs in WebKit or the operating system. Report those to Apple.

## Supported versions

Fixes go into the newest release. Apps already installed keep their build, so
ship the fix in your app.

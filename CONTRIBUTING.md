# Contributing

Hyperkit is a contract between a server and an app. Servers you cannot see
speak it, and installed apps keep the build they have. Read
[AGENTS.md](AGENTS.md) before you change anything. Its rules apply to people
too.

## Run the tests

The Swift package:

```sh
swift test
```

The Elixir package:

```sh
cd elixir
mix deps.get
mix test
```

The site:

```sh
cd site
npm ci
node build.mjs
```

## Send a change

- One pull request per change.
- A change to behaviour needs a contract test in
  `Tests/HyperkitTests/ContractTests.swift` and an update to
  `docs/protocol.md`. Say what a browser and an old app do with it.
- Add an entry to [CHANGELOG.md](CHANGELOG.md).
- Keep `README.md` and `PROMPT.md` true.
- Never rename or remove a name on the wire. Add a new one and keep reading
  the old.

## Report a security issue

Do not open a public issue. See [SECURITY.md](SECURITY.md).

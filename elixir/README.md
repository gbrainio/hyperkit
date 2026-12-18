# Hyperkit for Phoenix

The server's side of [Hyperkit](../README.md), for Phoenix apps and any Plug app.

Hyperkit's protocol is attributes, meta tags and headers, and a server needs no
library to speak it. This package holds the few things a server does with code
rather than markup:

- `Hyperkit.Shell`: whether a request or a LiveView is from the app, and which
  build of it.
- `Hyperkit.Probe`: taking and keeping the reports the app's performance probe
  sends, and giving them back to whoever works on the page.
- `Hyperkit.Components`: the tabs, the page's header, the title's menu, the
  sidebar and inspector panes, and the probe's meta tags, as function
  components that write the protocol's attributes and nothing else.
- `Hyperkit.Images`: a picture at the size the screen needs, made once and kept
  beside the original, and the `srcset` that asks for it.

## The page's half of the extensions

The app's extensions (docs/extensions.md) each have a module for the page,
shipped here and exported by name from `package.json`: `hyperkit/dictation`,
`hyperkit/dictation.css`, `hyperkit/mic_picker`, `hyperkit/purchases` and
`hyperkit/shell`. Import one by that name:

```js
import {dictate} from "hyperkit/dictation"
import {settle, openOutside} from "hyperkit/shell"
```

The name resolves wherever the folder with `package.json` is the package
`hyperkit`:

- **Installed from Hex**, it is `deps/hyperkit`, and Phoenix's esbuild config
  (`NODE_PATH` set to your `deps`) finds it as it finds LiveView.
- **Installed from GitHub** (`sparse: "elixir"`), the folder is
  `deps/hyperkit/elixir`. Name it in `assets/package.json` as Phoenix names
  its own, and run `npm install` in `assets`:

  ```json
  {"dependencies": {"hyperkit": "file:../deps/hyperkit/elixir"}}
  ```

  (From Hex, the same line is `file:../deps/hyperkit`.)

The path an older page imports by, through the `deps` folder's layout
(`hyperkit/elixir/priv/static/dictation.js` from a GitHub install), still
works, and `hyperkit/priv/static/<file>` is exported too; the names above are
the ones that do not depend on where the package was installed from.

Take the stylesheet as `hyperkit/dictation.css` (or copy
`priv/static/dictation.css` and restyle). See the head of
`priv/static/dictation.js` for the options and hooks.

Beside them, `priv/static/shell.js` has the small pieces every page in the
shell ends up needing: `settle({page, pinned})` puts back a page that fills
its window after WebKit moved it for the keyboard, and `openOutside(url)`
opens an https address in the system's browser (a new tab in a browser).
`dictation.js` also exports `keepListening` (for LiveView's
`onBeforeElUpdated`), `saidSince` (for a page that keeps words said after it
went) and `sharesMicrophone`.

`priv/static/purchases.js` is buying through the App Store, where the app
offers it (the protocol's "Purchases"): `available()`, `products(ids)`,
`buy(id, {account})`, `current(ids)`, `restore()`, `manage()` and
`onPurchase(fn)`. In a browser `available()` is false and the rest answer
empty, so a page offers its own way of paying. What `buy` hands back is the
transaction as Apple signed it: post it to your server and verify it there
(Apple's App Store Server Library, or any JWS check against Apple's root
certificate) before anything is unlocked.

In a browser there is no dictation. Pass `app: {link, note}` and, on a Mac,
an iPhone or an iPad, the microphone shows crossed out and opens the page in
your app instead: `link` is your app's URL with `{url}` for the page's
address (`myapp://open?url={url}`, a scheme your app declares in
`CFBundleURLTypes` and answers in `onOpenURL`), and `note` is an element of
yours that says where to get the app. Without `app`, nothing shows.

## Install

```elixir
def deps do
  [
    {:hyperkit, github: "hyperkitapp/hyperkit", sparse: "elixir", tag: "0.38.15"}
  ]
end
```

Once the package is on Hex, the line is `{:hyperkit, "~> 0.38"}`.

The package lives in the `elixir/` folder of the Swift package's repository and
takes its version from the same release tag (`mix.exs` and `package.json` say
the same version; CI checks). It needs `plug` and `jason`.
`Hyperkit.Shell` reads LiveView sockets and `Hyperkit.Components` is compiled
only when your app has `phoenix_live_view`; everything else works in a plain
Plug app.

## Is this the app?

The app adds `<Product>/<build>` to its web views' user agent
(`configuration.userAgentProduct` and `configuration.build` in Swift):

```
Mozilla/5.0 (iPhone; ...) Mobile/15E148 MyAppShell/14
```

Name the product once:

```elixir
# config/config.exs
config :hyperkit, product: "MyAppShell"
```

or pass it to each call. With neither, it is `"Hyperkit"`, the Swift default.

```elixir
Hyperkit.Shell.app?(conn)                  # true in the app's web views
Hyperkit.Shell.build(conn)                 # 14, or nil in a browser
Hyperkit.Shell.app?(conn, "OtherShell")    # another product
Hyperkit.Shell.app?(user_agent_string)     # a string works too
```

Use it to leave something out of the app's pages, or to give a newer build
something an older one draws wrong: `(Hyperkit.Shell.build(socket) || 0) > 24`.
Do not use it to decide whether to send declarations; send them always.

**A LiveView** asks with its socket, in `mount/3`, the only place LiveView gives
out the user agent:

```elixir
def mount(_params, _session, socket) do
  {:ok, assign(socket, app?: Hyperkit.Shell.app?(socket))}
end
```

The endpoint must pass the user agent to the socket, or a connected LiveView
never knows it is in the app (its first, disconnected render still does, from
the request):

```elixir
# endpoint.ex
socket "/live", Phoenix.LiveView.Socket,
  websocket: [connect_info: [:user_agent, session: @session_options]]
```

## The markup, as components

Every declaration is an attribute you can write by hand; the components write
the same attributes, so a typo is a compile warning rather than a tab that
never appears. Each takes `class` and any other attribute, and its words are
your own markup. `import Hyperkit.Components` in your `html_helpers`.

A grocery delivery app, with four tabs:

```heex
<%!-- layouts/app.html.heex --%>
<.shell_tabs hidden={@checkout?} class="tabbar">
  <.shell_tab id="shop" icon="basket" navigate={~p"/shop"} current={@tab == :shop}>Shop</.shell_tab>
  <.shell_tab id="orders" icon="shippingbox" navigate={~p"/orders"} current={@tab == :orders}>Orders</.shell_tab>
  <.shell_tab id="basket" icon="cart" navigate={~p"/basket"} current={@tab == :basket}>Basket</.shell_tab>
  <.shell_tab id="account" icon="person" navigate={~p"/account"} current={@tab == :account}>Account</.shell_tab>
</.shell_tabs>
```

A page's header, which the app draws as its bar, with a button that opens a
sheet and a title that opens a menu of the person's shopping lists:

```heex
<.shell_header class="page-header">
  <.shell_title>{@list.name}</.shell_title>
  <.shell_subtitle>Delivered by {@slot}</.shell_subtitle>
  <.shell_item item="add" icon="plus" label="Add an item" present="sheet" navigate={~p"/lists/#{@list}/add"}>
    Add
  </.shell_item>
</.shell_header>

<.shell_menu>
  <.shell_menu_group label="Lists">
    <.shell_menu_item :for={list <- @lists} navigate={~p"/lists/#{list}"} present="inline" current={list.id == @list.id}>
      <.shell_title>{list.name}</.shell_title>
      <.shell_subtitle>{length(list.items)} items</.shell_subtitle>
    </.shell_menu_item>
  </.shell_menu_group>
</.shell_menu>
```

The aisles as a sidebar a wide window draws natively, at an address of its
own, and the basket's total as an inspector:

```heex
<.shell_sidebar pane={~p"/aisles"} class="aisles">
  <.link :for={aisle <- @aisles} navigate={~p"/shop/#{aisle}"}>{aisle.name}</.link>
</.shell_sidebar>
<.shell_inspector pane={~p"/basket/summary"}>…</.shell_inspector>
```

| Component | Writes |
|---|---|
| `shell_tabs` | `<nav data-shell-tabs>`, `="hidden"` with `hidden` |
| `shell_tab` | `<a data-shell-tab>`: `icon`, `current` (`aria-current="page"`), `root`, `section`, `section_icon`, `place`, `label`, `account` |
| `shell_header` | `<header data-shell-chrome="header">`, `title` as its `data-shell-title` |
| `shell_title`, `shell_subtitle`, `shell_mark` | `<span data-shell-title>`, `data-shell-subtitle`, `data-shell-mark` |
| `shell_item` | `data-shell-item`: `icon`, `label`, `toolbar_only`, `present`; a link given `href`/`navigate`/`patch`, else a button |
| `shell_menu`, `shell_menu_group`, `shell_menu_item` | `<nav data-shell-menu>`, `<div role="group" aria-label>`, a link with `icon`, `label`, `current`, `present` |
| `shell_sidebar`, `shell_inspector` | `<aside data-shell-sidebar>`, `<aside data-shell-inspector>`, with `pane` (an address, or `true` for the page's own) as `data-shell-pane` |

`present` is a link's `data-shell`. What each attribute does, and what a
browser and an older app do with it, is in [the protocol](../docs/protocol.md),
section 3.

### Headers

A controller (or a plug) says two things in headers:

```elixir
# The promo page opens as a sheet when a link that said nothing led to it.
conn |> Hyperkit.Shell.put_present(:sheet) |> render(:promo)

# Builds older than 40 show an update card instead of the page.
plug :minimum_build
defp minimum_build(conn, _), do: Hyperkit.Shell.put_minimum_build(conn, 40)
```

`put_present/2` takes `:sheet`, `:popover` or `:external`, the values the app
reads from `X-Shell-Present`, and raises on any other. `put_minimum_build/2`
takes a whole number of 0 or more (`X-Shell-Minimum-Build`).

## How a screen performs

A page that carries `<meta name="shell:probe" content="/probe">` is measured by
the app while it shows, and every ten seconds the page posts one JSON report to
that path. The report's keys are in [the protocol](../docs/protocol.md), "How a
screen performs"; [`skills/hyperkit-perf`](../skills/hyperkit-perf/SKILL.md) says
how to read them and what fixes each kind of cost.

Mount the plug that takes the reports:

```elixir
# router.ex
pipeline :probe do
  plug :accepts, ["json"]
  plug :fetch_session
  plug :require_signed_in   # your own sign-in check, the same as your pages'
end

scope "/" do
  pipe_through :probe

  forward "/probe", Hyperkit.Probe.Plug,
    store: {Hyperkit.Probe.FileStore, path: "tmp/probes/reports.jsonl"},
    who: &MyAppWeb.Probe.who/1
end
```

```elixir
defmodule MyAppWeb.Probe do
  # Who sent the report, kept with it as "by".
  def who(conn), do: conn.assigns.current_user.email
end
```

- `POST /probe` keeps the report: `204` when kept, `422` when the store dropped
  it, `400` when the body is not a JSON object.
- `GET /probe` gives back a JSON list: the newest report for each page, newest
  first. Point an agent at it.

**No forgery check.** The report comes by `navigator.sendBeacon`, which sends the
page's cookies but cannot send a CSRF token. Mount the plug in a pipeline
without `:protect_from_forgery`, or every report is refused.

**Your own sign-in.** Do keep the route behind the sign-in your pages have. The
reports describe your pages, and the route takes writes; without the forgery
check, a forged report can at most add a line to the log, which is why the
protocol says to take reports only from people you trust.

**`who:`** is a captured function (`&MyAppWeb.Probe.who/1`) or
`{module, function, args}`, called with the conn first. Not an anonymous `fn`:
a Phoenix router keeps its options at compile time and cannot keep one.

The plug reads the body either way: decoded by `Plug.Parsers` (the endpoint
Phoenix generates parses JSON) or raw when nothing read it.

### Where reports are kept

`Hyperkit.Probe.FileStore` keeps them as lines of a JSON file, each with who
sent it (`"by"`) and when it came (`"received"`). Its options go with the store,
as above, or in config:

```elixir
config :hyperkit, Hyperkit.Probe.FileStore, path: "/var/lib/my_app/probes.jsonl"
```

| Option | Default | |
|---|---|---|
| `:path` | (required) | the file; its folder is made when the first report comes |
| `:max_bytes` | 5 MB | past this the file starts again; the old one is kept as `reports.1.jsonl`, one only |
| `:max_report` | 200 KB | a longer report is dropped |
| `:lines` | 2000 | how many of the newest lines `latest/1` reads |

Anything but a version-1 report is dropped. A page is its URL's path, so one
page with any query is one page.

Another store (a table, memory) is a module with the two callbacks of
`Hyperkit.Probe`, `put(report, by, opts)` and `latest(opts)`, given as
`store: MyStore` or `store: {MyStore, opts}`.

### The meta tags

```heex
<%!-- root.html.heex, in <head> --%>
<Hyperkit.Components.probe :if={@probe?} path={~p"/probe"} />
<Hyperkit.Components.probe :if={@probe?} path={~p"/probe"} heat />
```

`heat` adds `<meta name="shell:probe-heat" content="on">`: the page draws its
costliest parts over itself, red as they cost. A browser ignores both tags.
Take them out when the measuring is done, or keep them behind a setting.

## Pictures at the size they are shown

A page draws a picture a few hundred points wide, but a browser decodes every
picture at its full size. A phone's screenshot is about 4 megapixels; thirty of
them in a conversation are 120 megapixels to decode and hold, and a phone doing
that while it scrolls drops frames and draws blank blocks. The probe shows it as
`dom.megapixels` in the hundreds and as `oversizedImages`.

The page names the sizes it could use; the browser asks for the one that fits:

```heex
<img
  src={"/files/#{@id}?w=960"}
  srcset={Hyperkit.Images.srcset("/files/#{@id}")}
  sizes="(max-width: 767px) 100vw, 28rem"
  loading="lazy"
  decoding="async"
  alt="..."
/>
```

`srcset/2` writes `"/files/7?w=480 480w, /files/7?w=960 960w"` (other sides:
`srcset(url, [160, 480])`). `sizes` says how wide the picture is drawn: the
whole width on a phone and 28rem on a wide window, above; a square in a grid is
`sizes="8rem"`. Without `sizes` the browser takes the screen's width. It
multiplies by the pixel ratio itself: a 390-point phone at 3x takes the 960
copy for a picture across the screen.

The server makes the copy once and keeps it:

```elixir
def show(conn, %{"id" => id} = params) do
  original = MyApp.Files.path!(id)
  path = Hyperkit.Images.sized(original, Hyperkit.Images.side(params["w"]))

  conn
  |> put_resp_content_type(MIME.from_path(path))
  |> put_resp_header("cache-control", "private, max-age=31536000, immutable")
  |> send_file(200, path)
end
```

- `sized(path, side, opts)` gives the path of a copy at most `side` pixels wide
  (its height in proportion, as a `srcset` width promises), `photo.w480.png` beside `photo.png`. It is made the first time and
  found after that, written under a temporary name and moved into place. PNG
  stays PNG (a screenshot keeps its edges), JPEG stays JPEG. The original comes
  back, and nothing is written, for anything but PNG and JPEG, a picture no
  larger than the side, a `nil` side, or no way to resize. The original's folder
  must be writable.
- `side(value, sides \\ [160, 480, 960])` takes `?w=` only when it is on the
  list, else `nil`, so a stranger cannot fill the disk by asking for every size.

What resizes is a driver: ImageMagick when it is on the `PATH` (version 7's
`magick`, or version 6's `convert` and `identify`), else `sips` on a Mac, else
none and every picture is served as it is. Install ImageMagick in the image you
deploy. Pin one:

```elixir
config :hyperkit, Hyperkit.Images, driver: Hyperkit.Images.Sips
# or per call: Hyperkit.Images.sized(path, 480, driver: Hyperkit.Images.Magick)
```

A driver of your own is a module with the `Hyperkit.Images.Driver` callbacks:
`available?/0`, `resize(source, side, dest)` and `dimensions(path)`.

## Tests

```bash
cd elixir
mix deps.get
mix format --check-formatted
mix test
```

CI runs these on every pull request, and `mix hex.build`.

The picture tests make their PNGs in the test and run with each driver the
machine has; with neither `magick` nor `sips` they are skipped.

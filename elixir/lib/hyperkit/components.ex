if Code.ensure_loaded?(Phoenix.Component) do
  defmodule Hyperkit.Components do
    @moduledoc """
    Hyperkit's declarations as function components. Compiled only when
    `phoenix_live_view` is a dependency of your app.

        # root.html.heex, in <head>
        <Hyperkit.Components.probe :if={@probe?} path={~p"/probe"} heat={false} />

    Or `import Hyperkit.Components` and write `<.probe path="/probe" />`.

    Each component writes the attributes `docs/protocol.md` defines and
    nothing else, so a browser draws exactly what your own markup would. Every
    one takes `class` and any other attribute you give it, and its words and
    pictures are your own markup, in its inner block:

        <.shell_tabs class="tabbar">
          <.shell_tab id="shop" icon="basket" navigate={~p"/shop"} current={@tab == :shop}>Shop</.shell_tab>
          <.shell_tab id="orders" icon="shippingbox" navigate={~p"/orders"} current={@tab == :orders}>Orders</.shell_tab>
        </.shell_tabs>

    A link component (`shell_tab/1`, `shell_menu_item/1`, and `shell_item/1`
    given an address) is `Phoenix.Component.link/1`: give it `href`,
    `navigate` or `patch`, as you would a `<.link>`.
    """
    use Phoenix.Component

    # The values a link's `data-shell` can say (the protocol's "How a
    # navigation is presented").
    @presentations ~w(push sheet popover window dismiss external root inline)

    @doc """
    Asks the app to measure how the page's screen performs and post a report
    to `path` (the protocol's "How a screen performs"; `Hyperkit.Probe.Plug`
    takes it). With `heat`, the page also draws its costliest parts over
    itself, red as they cost.

    A browser ignores both tags, and the app measures nothing on a page
    without them. Take them out when the measuring is done, or put them
    behind a setting with `:if`.
    """
    attr :path, :string, required: true, doc: "where the page posts its report: same origin"
    attr :heat, :boolean, default: false, doc: "draw the hotspots over the page"

    def probe(assigns) do
      ~H"""
      <meta name="shell:probe" content={@path} />
      <meta :if={@heat} name="shell:probe-heat" content="on" />
      """
    end

    @doc """
    The tab bar: your navigation, `<nav data-shell-tabs>` (the protocol's
    "Tabs"). Put a `shell_tab/1` in it for each tab, and render the same tabs,
    with the same ids, on every page.

        <.shell_tabs>
          <.shell_tab id="shop" icon="basket" navigate={~p"/shop"} current>Shop</.shell_tab>
          <.shell_tab id="basket" icon="cart" navigate={~p"/basket"}>Basket</.shell_tab>
        </.shell_tabs>

    With `hidden`, the app keeps the tabs and hides the bar while this page is
    on top (`data-shell-tabs="hidden"`): a checkout, whose Pay button is the
    bottom of a phone. A browser shows the nav as it is, either way.
    """
    attr :hidden, :boolean,
      default: false,
      doc: ~s(hide the bar on this page: data-shell-tabs="hidden")

    attr :rest, :global, doc: "any other attribute of the nav"
    slot :inner_block, required: true

    def shell_tabs(assigns) do
      ~H"""
      <nav data-shell-tabs={if @hidden, do: "hidden", else: true} {@rest}>
        {render_slot(@inner_block)}
      </nav>
      """
    end

    @doc """
    A tab: a link with `data-shell-tab`, inside `shell_tabs/1`. Its words are
    its inner block.

        <.shell_tab id="orders" icon="shippingbox" navigate={~p"/orders"} current={@tab == :orders}>
          Orders
        </.shell_tab>

    `id` is the tab's stable id (`data-shell-tab`), not the element's HTML
    id. `icon` is a name from the app's map or an SF Symbol's own name.
    `current` marks the selected tab (`aria-current="page"`).

    `account` says the tab is the person, not a section
    (`data-shell-account`); `account={false}` says a tab with the id
    `account` is a section after all. Left out, the app decides by the id.
    """
    attr :id, :string, required: true, doc: "the tab's stable id: data-shell-tab"
    attr :icon, :string, default: nil, doc: "data-shell-icon"
    attr :current, :boolean, default: false, doc: ~s(the selected tab: aria-current="page")

    attr :root, :string,
      default: nil,
      doc: "the page the tab opens, when its own page is the list beside it: data-shell-root"

    attr :section, :string,
      default: nil,
      doc: "the section, plural, as a wide window words it: data-shell-section"

    attr :section_icon, :string,
      default: nil,
      doc: "the drawer button's icon: data-shell-section-icon"

    attr :place, :string,
      default: nil,
      doc: "the place, singular, as a phone's bar words it: data-shell-place"

    attr :label, :string,
      default: nil,
      doc: "the tab's words apart from its name (an account's email): data-shell-label"

    attr :account, :boolean, default: nil, doc: "the tab is the person: data-shell-account"

    attr :rest, :global,
      include: ~w(href navigate patch replace method),
      doc: "the link's address and any other attribute"

    slot :inner_block, required: true

    def shell_tab(assigns) do
      ~H"""
      <.link
        data-shell-tab={@id}
        data-shell-icon={@icon}
        aria-current={@current && "page"}
        data-shell-root={@root}
        data-shell-section={@section}
        data-shell-section-icon={@section_icon}
        data-shell-place={@place}
        data-shell-label={@label}
        data-shell-account={account(@account)}
        {@rest}
      >
        {render_slot(@inner_block)}
      </.link>
      """
    end

    defp account(true), do: true
    defp account(false), do: "false"
    defp account(nil), do: nil

    @doc """
    Your page's header, `<header data-shell-chrome="header">` (the protocol's
    "The page's header"): the app draws its bar from it. Put the title in a
    `shell_title/1`, the line under it in a `shell_subtitle/1`, a picture
    beside it in a `shell_mark/1`, and each control the bar draws as a button
    in a `shell_item/1`.

        <.shell_header class="page-header">
          <.shell_mark><img src={~p"/images/greengrocer.png"} alt="" /></.shell_mark>
          <.shell_title>Fruit</.shell_title>
          <.shell_subtitle>Delivered by 6pm</.shell_subtitle>
          <.shell_item item="action" icon="magnifyingglass" navigate={~p"/shop/search"}>Search</.shell_item>
        </.shell_header>

    `title` says the title as a value on the header itself
    (`data-shell-title="Fruit"`): it wins over a `shell_title/1` inside, and
    it is the only title an app of 0.1.2 or earlier reads.

    The app hides nothing of yours: hide the header in your CSS under
    `.shell-toolbar`, where the app draws the bar.
    """
    attr :title, :string,
      default: nil,
      doc: "the title, as a value on the header: data-shell-title"

    attr :rest, :global, doc: "any other attribute of the header"
    slot :inner_block

    def shell_header(assigns) do
      ~H"""
      <header data-shell-chrome="header" data-shell-title={@title} {@rest}>
        {render_slot(@inner_block)}
      </header>
      """
    end

    @doc """
    A title, `<span data-shell-title>`: inside `shell_header/1`, the bar's
    title; inside `shell_menu_item/1`, the item's words.
    """
    attr :rest, :global
    slot :inner_block, required: true

    def shell_title(assigns) do
      ~H"""
      <span data-shell-title {@rest}>{render_slot(@inner_block)}</span>
      """
    end

    @doc """
    The line under a title, `<span data-shell-subtitle>`: inside
    `shell_header/1`, drawn under the bar's title on a phone; inside
    `shell_menu_item/1`, the item's second line.
    """
    attr :rest, :global
    slot :inner_block, required: true

    def shell_subtitle(assigns) do
      ~H"""
      <span data-shell-subtitle {@rest}>{render_slot(@inner_block)}</span>
      """
    end

    @doc """
    A picture beside the bar's title, `<span data-shell-mark>`, inside
    `shell_header/1`: an `<img>` or `<svg>` in it, or a lettered badge.
    """
    attr :rest, :global
    slot :inner_block, required: true

    def shell_mark(assigns) do
      ~H"""
      <span data-shell-mark {@rest}>{render_slot(@inner_block)}</span>
      """
    end

    @doc """
    A control the app draws as a toolbar button (`data-shell-item`). A tap on
    the button clicks it. Given `href`, `navigate` or `patch` it is a link,
    else a `<button type="button">` (give it `phx-click`).

        <.shell_item item="add" icon="plus" label="New list" present="sheet" navigate={~p"/lists/new"}>
          New list
        </.shell_item>
        <.shell_item item="inspector" phx-click={JS.toggle(to: "#nutrition")}>Nutrition</.shell_item>

    `item` is its role: `back`, `close`, `action`, `account`, `sidebar`,
    `inspector`, or a name of your own. `label` is its words in the bar
    (`data-shell-label`), else its `aria-label`, else its text. With
    `toolbar_only` a wide window's toolbar draws it and a phone's bar does not
    (`data-shell-toolbar="only"`). `present` is how its link opens
    (`data-shell`).
    """
    attr :item, :string, required: true, doc: "the control's role: data-shell-item"
    attr :icon, :string, default: nil, doc: "data-shell-icon"
    attr :label, :string, default: nil, doc: "its words in the bar: data-shell-label"

    attr :toolbar_only, :boolean,
      default: false,
      doc: ~s(a wide window's toolbar only: data-shell-toolbar="only")

    attr :present, :string,
      default: nil,
      values: [nil | @presentations],
      doc: "how its link opens: data-shell"

    attr :rest, :global,
      include: ~w(href navigate patch replace method disabled type form name value)

    slot :inner_block, required: true

    def shell_item(assigns) do
      assigns =
        assign(
          assigns,
          :link?,
          Enum.any?(~w(href navigate patch)a, &Map.has_key?(assigns.rest, &1))
        )

      ~H"""
      <.link
        :if={@link?}
        data-shell-item={@item}
        data-shell-icon={@icon}
        data-shell-label={@label}
        data-shell-toolbar={@toolbar_only && "only"}
        data-shell={@present}
        {@rest}
      >
        {render_slot(@inner_block)}
      </.link>
      <button
        :if={!@link?}
        type="button"
        data-shell-item={@item}
        data-shell-icon={@icon}
        data-shell-label={@label}
        data-shell-toolbar={@toolbar_only && "only"}
        data-shell={@present}
        {@rest}
      >
        {render_slot(@inner_block)}
      </button>
      """
    end

    @doc """
    The title's menu, `<nav data-shell-menu>` (the protocol's "Where the
    title leads"): the bar's title opens a native pull-down menu of its
    links. Put a `shell_menu_item/1` in it for each, in `shell_menu_group/1`s
    for sections.

        <.shell_menu>
          <.shell_menu_item navigate={~p"/lists/new"} present="sheet" icon="plus">New list</.shell_menu_item>
          <.shell_menu_group label="Lists">
            <.shell_menu_item :for={list <- @lists} navigate={~p"/lists/\#{list.id}"} present="inline" current={list.id == @list.id}>
              <.shell_title>{list.name}</.shell_title>
              <.shell_subtitle>{list.count} items</.shell_subtitle>
            </.shell_menu_item>
          </.shell_menu_group>
        </.shell_menu>

    A browser shows the nav as the links it is. An app of 0.1.2 or earlier
    ignores it: give the same links a place in the page too.
    """
    attr :rest, :global
    slot :inner_block, required: true

    def shell_menu(assigns) do
      ~H"""
      <nav data-shell-menu {@rest}>{render_slot(@inner_block)}</nav>
      """
    end

    @doc """
    A section of the title's menu, headed by `label`:
    `<div role="group" aria-label="...">`.
    """
    attr :label, :string, required: true, doc: "the section's heading: aria-label"
    attr :rest, :global
    slot :inner_block, required: true

    def shell_menu_group(assigns) do
      ~H"""
      <div role="group" aria-label={@label} {@rest}>{render_slot(@inner_block)}</div>
      """
    end

    @doc """
    An item of the title's menu: a link. Its words are its `label`
    (`data-shell-label`), else a `shell_title/1` inside it, else its text; a
    `shell_subtitle/1` inside is its second line. `current` is the page in
    view, drawn with a checkmark (`aria-current="page"`). `present` is how it
    opens (`data-shell`): `inline` replaces the screen's page in place, so
    the stack does not grow.
    """
    attr :icon, :string, default: nil, doc: "data-shell-icon"
    attr :label, :string, default: nil, doc: "its words: data-shell-label"
    attr :current, :boolean, default: false, doc: ~s(the page in view: aria-current="page")

    attr :present, :string,
      default: nil,
      values: [nil | @presentations],
      doc: "how it opens: data-shell"

    attr :rest, :global,
      include: ~w(href navigate patch replace method),
      doc: "the link's address and any other attribute"

    slot :inner_block, required: true

    def shell_menu_item(assigns) do
      ~H"""
      <.link
        data-shell={@present}
        data-shell-icon={@icon}
        data-shell-label={@label}
        aria-current={@current && "page"}
        {@rest}
      >
        {render_slot(@inner_block)}
      </.link>
      """
    end

    @doc """
    The page's own sidebar, `<aside data-shell-sidebar>` (the protocol's
    "The page's sidebar"): on a wide window, a link to the same path as one
    of its links loads in place.

    With `pane`, it is also a page of its own (the protocol's "Panes"), which
    a wide window draws as the platform's sidebar column: `pane="/aisles"`
    is its address, and `pane` alone (`pane={true}`) means the same address
    as the page.

        <.shell_sidebar pane={~p"/aisles"} class="aisles">
          <.link :for={aisle <- @aisles} navigate={~p"/shop/\#{aisle}"}>{aisle.name}</.link>
        </.shell_sidebar>

    The main page hides its copy in a wide window:
    `html.shell-panes [data-shell-pane] { display: none; }`.
    """
    attr :pane, :any,
      default: nil,
      doc: "a page of its own: an address, or true for the page's own"

    attr :rest, :global
    slot :inner_block, required: true

    def shell_sidebar(assigns) do
      ~H"""
      <aside data-shell-sidebar data-shell-pane={pane(@pane)} {@rest}>
        {render_slot(@inner_block)}
      </aside>
      """
    end

    @doc """
    The page's trailing column as a pane of its own,
    `<aside data-shell-inspector data-shell-pane>` (the protocol's "Panes"):
    a wide window draws it as the platform's inspector, with its own show and
    hide. `pane` is its address, or `true` for the page's own.

        <.shell_inspector pane={~p"/basket/summary"}>…</.shell_inspector>
    """
    attr :pane, :any, required: true, doc: "its address, or true for the page's own"
    attr :rest, :global
    slot :inner_block, required: true

    def shell_inspector(assigns) do
      ~H"""
      <aside data-shell-inspector data-shell-pane={pane(@pane)} {@rest}>
        {render_slot(@inner_block)}
      </aside>
      """
    end

    defp pane(address) when is_binary(address) or address in [true, false, nil], do: address

    defp pane(other),
      do: raise(ArgumentError, "a pane is an address or true, got: #{inspect(other)}")
  end
end

defmodule Hyperkit.ComponentsTest do
  use ExUnit.Case, async: true
  import Phoenix.Component
  import Phoenix.LiveViewTest

  test "the probe's meta names the path the report goes to" do
    html = render_component(&Hyperkit.Components.probe/1, path: "/probe")
    assert html =~ ~s(<meta name="shell:probe" content="/probe">)
    refute html =~ "shell:probe-heat"
  end

  test "with heat, the page is also asked to draw its hotspots" do
    html = render_component(&Hyperkit.Components.probe/1, path: "/probe", heat: true)
    assert html =~ ~s(<meta name="shell:probe" content="/probe">)
    assert html =~ ~s(<meta name="shell:probe-heat" content="on">)
  end

  test "it is left out with :if, like any component" do
    page = fn assigns ->
      ~H"""
      <Hyperkit.Components.probe :if={@on} path="/probe" />
      """
    end

    html = render_component(page, on: false)

    refute html =~ "shell:probe"
  end
end

defmodule Hyperkit.ComponentsVocabularyTest do
  use ExUnit.Case, async: true
  import Phoenix.Component
  import Phoenix.LiveViewTest
  import Hyperkit.Components

  # Each opening tag of `name` in the rendered HTML, as its attributes
  # (name and value, "" for one written bare), sorted, so they are asserted
  # whole and in any order.
  defp tags(html, name) do
    ~r/<#{name}(\s[^>]*)?>/
    |> Regex.scan(html, capture: :all_but_first)
    |> Enum.map(fn
      [] ->
        []

      [attrs] ->
        ~r/([^\s=]+)(?:="([^"]*)")?/
        |> Regex.scan(attrs)
        |> Enum.map(fn
          [_, name] -> {name, ""}
          [_, name, value] -> {name, value}
        end)
        |> Enum.reject(fn {name, _} -> name == "/" end)
        |> Enum.sort()
    end)
  end

  describe "tabs" do
    test "a nav of tab links, with their ids, icons and the one selected" do
      assigns = %{tab: :orders}

      html =
        rendered_to_string(~H"""
        <.shell_tabs class="tabbar">
          <.shell_tab id="shop" icon="basket" href="/shop" current={@tab == :shop}>Shop</.shell_tab>
          <.shell_tab id="orders" icon="shippingbox" href="/orders" current={@tab == :orders}>
            Orders
          </.shell_tab>
          <.shell_tab id="basket" icon="cart" href="/basket">Basket</.shell_tab>
          <.shell_tab id="account" icon="person" href="/account" class="me">Account</.shell_tab>
        </.shell_tabs>
        """)

      assert [[{"class", "tabbar"}, {"data-shell-tabs", ""}]] = tags(html, "nav")

      assert tags(html, "a") == [
               [{"data-shell-icon", "basket"}, {"data-shell-tab", "shop"}, {"href", "/shop"}],
               [
                 {"aria-current", "page"},
                 {"data-shell-icon", "shippingbox"},
                 {"data-shell-tab", "orders"},
                 {"href", "/orders"}
               ],
               [{"data-shell-icon", "cart"}, {"data-shell-tab", "basket"}, {"href", "/basket"}],
               [
                 {"class", "me"},
                 {"data-shell-icon", "person"},
                 {"data-shell-tab", "account"},
                 {"href", "/account"}
               ]
             ]

      assert html =~ ~r/>\s*Orders\s*</
    end

    test "a page that hides the bar says hidden" do
      html =
        render_component(&shell_tabs/1,
          hidden: true,
          inner_block: [%{inner_block: fn _, _ -> "" end}]
        )

      assert [[{"data-shell-tabs", "hidden"}]] = tags(html, "nav")
    end

    test "a tab's root, section, place, label and account" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.shell_tab
          id="account"
          href="/account/switch"
          root="/account"
          section="Accounts"
          section_icon="person.2"
          place="Account"
          label="sam@example.com"
          account
        >
          Account
        </.shell_tab>
        <.shell_tab id="account" href="/account" account={false}>Account</.shell_tab>
        """)

      assert tags(html, "a") == [
               [
                 {"data-shell-account", ""},
                 {"data-shell-label", "sam@example.com"},
                 {"data-shell-place", "Account"},
                 {"data-shell-root", "/account"},
                 {"data-shell-section", "Accounts"},
                 {"data-shell-section-icon", "person.2"},
                 {"data-shell-tab", "account"},
                 {"href", "/account/switch"}
               ],
               [
                 {"data-shell-account", "false"},
                 {"data-shell-tab", "account"},
                 {"href", "/account"}
               ]
             ]
    end

    test "a tab navigates as a LiveView link does" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.shell_tab id="shop" navigate="/shop">Shop</.shell_tab>
        """)

      assert [attrs] = tags(html, "a")
      assert {"data-shell-tab", "shop"} in attrs
      assert {"href", "/shop"} in attrs
      assert {"data-phx-link", "redirect"} in attrs
    end
  end

  describe "the page's header" do
    test "a header with its title, line, mark and items" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.shell_header class="page-header" title="Fruit">
          <.shell_mark class="logo"><img src="/greengrocer.png" alt="" /></.shell_mark>
          <.shell_title class="name">Fruit</.shell_title>
          <.shell_subtitle>Delivered by 6pm</.shell_subtitle>
          <.shell_item item="action" icon="magnifyingglass" href="/shop/search">Search</.shell_item>
          <.shell_item item="add" icon="plus" label="New list" present="sheet" href="/lists/new">
            New list
          </.shell_item>
          <.shell_item item="inspector" toolbar_only phx-click="toggle">Nutrition</.shell_item>
        </.shell_header>
        """)

      assert tags(html, "header") == [
               [
                 {"class", "page-header"},
                 {"data-shell-chrome", "header"},
                 {"data-shell-title", "Fruit"}
               ]
             ]

      assert tags(html, "span") == [
               [{"class", "logo"}, {"data-shell-mark", ""}],
               [{"class", "name"}, {"data-shell-title", ""}],
               [{"data-shell-subtitle", ""}]
             ]

      assert html =~ ~r/<span[^>]*data-shell-mark[^>]*>\s*<img/

      assert tags(html, "a") == [
               [
                 {"data-shell-icon", "magnifyingglass"},
                 {"data-shell-item", "action"},
                 {"href", "/shop/search"}
               ],
               [
                 {"data-shell", "sheet"},
                 {"data-shell-icon", "plus"},
                 {"data-shell-item", "add"},
                 {"data-shell-label", "New list"},
                 {"href", "/lists/new"}
               ]
             ]

      assert tags(html, "button") == [
               [
                 {"data-shell-item", "inspector"},
                 {"data-shell-toolbar", "only"},
                 {"phx-click", "toggle"},
                 {"type", "button"}
               ]
             ]
    end

    test "a header with no title value says none" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.shell_header>
          <.shell_title>Basket</.shell_title>
        </.shell_header>
        """)

      assert [[{"data-shell-chrome", "header"}]] = tags(html, "header")
    end
  end

  describe "the title's menu" do
    test "a nav of links, in groups, with the page in view marked" do
      assigns = %{lists: [{1, "Weekly shop", "12 items"}, {2, "Party", "4 items"}], list: 1}

      html =
        rendered_to_string(~H"""
        <.shell_menu class="menu">
          <.shell_menu_item href="/lists/new" present="sheet" icon="plus">New list</.shell_menu_item>
          <.shell_menu_group label="Lists">
            <.shell_menu_item
              :for={{id, name, count} <- @lists}
              href={"/lists/#{id}"}
              present="inline"
              current={id == @list}
            >
              <.shell_title>{name}</.shell_title>
              <.shell_subtitle>{count}</.shell_subtitle>
            </.shell_menu_item>
          </.shell_menu_group>
        </.shell_menu>
        """)

      assert [[{"class", "menu"}, {"data-shell-menu", ""}]] = tags(html, "nav")

      assert tags(html, "div") == [[{"aria-label", "Lists"}, {"role", "group"}]]

      assert tags(html, "a") == [
               [{"data-shell", "sheet"}, {"data-shell-icon", "plus"}, {"href", "/lists/new"}],
               [{"aria-current", "page"}, {"data-shell", "inline"}, {"href", "/lists/1"}],
               [{"data-shell", "inline"}, {"href", "/lists/2"}]
             ]

      assert tags(html, "span") ==
               List.duplicate([[{"data-shell-title", ""}], [{"data-shell-subtitle", ""}]], 2)
               |> Enum.concat()

      assert html =~ ~r/<div[^>]*>\s*<a[^>]*>\s*<span data-shell-title>Weekly shop</
    end
  end

  describe "panes" do
    test "a sidebar, a pane at an address or the page's own, and an inspector" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.shell_sidebar class="aisles"><a href="/shop/fruit">Fruit</a></.shell_sidebar>
        <.shell_sidebar pane="/aisles">…</.shell_sidebar>
        <.shell_sidebar pane>…</.shell_sidebar>
        <.shell_inspector pane="/basket/summary" class="summary">…</.shell_inspector>
        """)

      assert tags(html, "aside") == [
               [{"class", "aisles"}, {"data-shell-sidebar", ""}],
               [{"data-shell-pane", "/aisles"}, {"data-shell-sidebar", ""}],
               [{"data-shell-pane", ""}, {"data-shell-sidebar", ""}],
               [
                 {"class", "summary"},
                 {"data-shell-inspector", ""},
                 {"data-shell-pane", "/basket/summary"}
               ]
             ]
    end

    test "a pane that is neither an address nor true is refused" do
      assert_raise ArgumentError, fn ->
        render_component(&shell_inspector/1,
          pane: 7,
          inner_block: [%{inner_block: fn _, _ -> "" end}]
        )
      end
    end
  end
end

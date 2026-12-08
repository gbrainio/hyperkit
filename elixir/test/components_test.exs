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

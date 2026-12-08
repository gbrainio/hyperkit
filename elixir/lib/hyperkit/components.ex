if Code.ensure_loaded?(Phoenix.Component) do
  defmodule Hyperkit.Components do
    @moduledoc """
    Hyperkit's meta tags as function components. Compiled only when
    `phoenix_live_view` is a dependency of your app.

        # root.html.heex, in <head>
        <Hyperkit.Components.probe :if={@probe?} path={~p"/probe"} heat={false} />

    Or `import Hyperkit.Components` and write `<.probe path="/probe" />`.
    """
    use Phoenix.Component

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
  end
end

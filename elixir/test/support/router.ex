# A Phoenix router that forwards to the probe's plug, as an app's would.
defmodule Hyperkit.ProbeTest.Router do
  use Phoenix.Router

  def who(_conn), do: "router"

  pipeline :probe do
    plug Plug.Parsers, parsers: [:json], pass: ["*/*"], json_decoder: Jason
  end

  scope "/" do
    pipe_through :probe
    forward "/probe", Hyperkit.Probe.Plug, who: &__MODULE__.who/1
  end
end

defmodule Hyperkit.MixProject do
  use Mix.Project

  # The same version as the Swift package: one release tag for both.
  @version "0.38.14"
  @source "https://github.com/hyperkitapp/hyperkit"

  def project do
    [
      app: :hyperkit,
      version: @version,
      elixir: "~> 1.15",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: if(Mix.env() == :test, do: ["lib", "test/support"], else: ["lib"]),
      deps: deps(),
      description: "Server-side helpers for Phoenix apps that Hyperkit wraps as native apps.",
      package: [
        licenses: ["MIT"],
        links: %{"GitHub" => @source},
        files: ~w(lib priv package.json mix.exs README.md)
      ],
      docs: [main: "readme", extras: ["README.md"], source_url: @source, source_ref: @version]
    ]
  end

  def application do
    [extra_applications: [:logger]]
  end

  defp deps do
    [
      {:plug, "~> 1.14"},
      {:jason, "~> 1.4"},
      {:phoenix, "~> 1.7", optional: true},
      {:phoenix_live_view, "~> 1.0", optional: true}
    ]
  end
end

defmodule Hyperkit.Probe do
  @moduledoc """
  Where the reports of how a screen performs are kept.

  A page that carries `<meta name="shell:probe" content="/probe">` is measured
  by the app while it shows: frames drawn and late, the phone's heat, the
  page's nodes, pictures and layers, and its costliest parts. Every ten
  seconds, and when the page goes away, the page posts one JSON report to
  that path with `navigator.sendBeacon`. The report's keys are in the
  protocol, "How a screen performs"; the `hyperkit-perf` skill says how to
  read them and what fixes each kind of cost.

  The server's part is to keep those reports where whoever works on the page
  (a person or an agent) can read them:

    * `Hyperkit.Probe.Plug` takes a report (POST) and gives back the newest
      for each page (GET).
    * A store keeps them. `Hyperkit.Probe.FileStore`, a JSON-lines file, is
      the default; a table or memory is a module with the two callbacks below.
    * `Hyperkit.Components.probe/1` puts the meta tags on a page.

  ## A store

  A store's options are the keyword list given with it
  (`store: {MyStore, opts}`), or `[]`.
  """

  @typedoc "A decoded report: `\"v\" => 1` and the keys in the protocol."
  @type report :: map()

  @doc """
  Keep a report, sent by `by` (whatever the plug's `:who` returned: a name,
  an id, `nil`). `:error` when the report is dropped.
  """
  @callback put(report(), by :: term(), opts :: keyword()) :: :ok | :error

  @doc "The newest report for each page, newest first."
  @callback latest(opts :: keyword()) :: [report()]

  @doc "The page a report is of: its URL's path, so one page with any query is one page."
  @spec page(report()) :: String.t() | nil
  def page(%{"url" => url}) when is_binary(url), do: URI.parse(url).path
  def page(_report), do: nil

  @doc false
  # `Module` or `{Module, opts}` as `{Module, opts}`.
  def store({module, opts}) when is_atom(module) and is_list(opts), do: {module, opts}
  def store(module) when is_atom(module) and not is_nil(module), do: {module, []}

  def store(other) do
    raise ArgumentError,
          "a probe store is a module or {module, opts}, got: #{inspect(other)}"
  end
end

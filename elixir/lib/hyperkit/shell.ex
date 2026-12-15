defmodule Hyperkit.Shell do
  @moduledoc """
  Whether a request is from the app, and which build of it; and the
  response headers a server sends the app (`put_present/2`,
  `put_minimum_build/2`).

  The app appends `<Product>/<build>` to its web views' user agent (the
  protocol's section 2, "Knowing a request is from the app"):

      Mozilla/5.0 (iPhone; ...) Mobile/15E148 MyAppShell/14

  The product is the app's `configuration.userAgentProduct`. Name it once in
  config, or pass it to each call:

      config :hyperkit, product: "MyAppShell"

  With neither, the product is `"Hyperkit"`, the Swift package's default.

  Use it to leave something out of the app's pages, or to give a newer build
  something an older one draws wrong. Do not use it to decide whether to send
  declarations: send them always, since a browser ignores them.

  ## A request or a LiveView

  Every function takes a `Plug.Conn`, a `Phoenix.LiveView.Socket`, or the
  user agent string itself.

  A LiveView reads the user agent with `Phoenix.LiveView.get_connect_info/2`,
  which works only in `mount/3`, and only when the endpoint passes the user
  agent to the socket:

      socket "/live", Phoenix.LiveView.Socket,
        websocket: [connect_info: [:user_agent, session: @session_options]]

  Without `:user_agent` in `connect_info`, a connected LiveView never knows it
  is in the app. Read it in `mount/3` and assign what you need:

      def mount(_params, _session, socket) do
        {:ok, assign(socket, app?: Hyperkit.Shell.app?(socket))}
      end
  """

  @doc """
  Whether this is the app, by `<product>/` in the user agent.

      iex> Hyperkit.Shell.app?("Mozilla/5.0 (iPhone) MyAppShell/14", "MyAppShell")
      true
      iex> Hyperkit.Shell.app?("Mozilla/5.0 (iPhone) Safari/604.1", "MyAppShell")
      false
  """
  @spec app?(Plug.Conn.t() | struct() | String.t() | nil, String.t() | nil) :: boolean()
  def app?(conn_or_socket, product \\ nil) do
    match?([_ | _], scan(conn_or_socket, product))
  end

  @doc """
  The app's build, an integer, or `nil` when this is not the app (or the
  build is not a number).

      iex> Hyperkit.Shell.build("Mozilla/5.0 (iPhone) MyAppShell/14", "MyAppShell")
      14
      iex> Hyperkit.Shell.build("Mozilla/5.0 (Macintosh) Safari/605.1.15", "MyAppShell")
      nil

  A build is compared, never matched exactly: `(Hyperkit.Shell.build(conn) || 0) > 24`.
  """
  @spec build(Plug.Conn.t() | struct() | String.t() | nil, String.t() | nil) :: integer() | nil
  def build(conn_or_socket, product \\ nil) do
    case scan(conn_or_socket, product) do
      [build | _] when build != "" -> String.to_integer(build)
      _ -> nil
    end
  end

  @doc """
  The user agent of a request, a LiveView socket, or a string as it is.
  `nil` when there is none.
  """
  @spec user_agent(Plug.Conn.t() | struct() | String.t() | nil) :: String.t() | nil
  def user_agent(%Plug.Conn{} = conn),
    do: conn |> Plug.Conn.get_req_header("user-agent") |> List.first()

  def user_agent(agent) when is_binary(agent) or is_nil(agent), do: agent

  if Code.ensure_loaded?(Phoenix.LiveView) do
    def user_agent(%Phoenix.LiveView.Socket{} = socket),
      do: Phoenix.LiveView.get_connect_info(socket, :user_agent)
  end

  # The values the app reads from `X-Shell-Present` (the protocol's "How a
  # navigation is presented"). It reads no other.
  @presents ~w(sheet popover external)

  @doc """
  Asks the app to present this page as a sheet, a popover, or outside the
  app (`X-Shell-Present`), when the page was reached by a link that said
  nothing. Set it before the response is sent: a controller's action, or a
  plug.

      conn |> Hyperkit.Shell.put_present(:sheet) |> render(:new)

  The app reads it only for `sheet`, `popover` and `external`, and only on a
  screen that already shows a page with no sheet or popover up; anywhere else
  the page loads where it was going. Any other value raises, since the app
  would ignore it. A link's own `data-shell` wins over it, and a browser
  ignores the header.

      iex> conn = Hyperkit.Shell.put_present(Plug.Test.conn(:get, "/basket/promo"), :popover)
      iex> Plug.Conn.get_resp_header(conn, "x-shell-present")
      ["popover"]
  """
  @spec put_present(Plug.Conn.t(), :sheet | :popover | :external | String.t()) :: Plug.Conn.t()
  def put_present(%Plug.Conn{} = conn, value) when is_atom(value) and not is_nil(value),
    do: put_present(conn, Atom.to_string(value))

  def put_present(%Plug.Conn{} = conn, value) when value in @presents,
    do: Plug.Conn.put_resp_header(conn, "x-shell-present", value)

  def put_present(%Plug.Conn{}, value) do
    raise ArgumentError,
          "X-Shell-Present is read only as one of #{Enum.join(@presents, ", ")}, got: #{inspect(value)}"
  end

  @doc """
  The oldest build of the app this server still serves
  (`X-Shell-Minimum-Build`). An app whose build is below it shows an update
  card instead of the page; 0 serves every build. Leave it off until you need
  it.

      iex> conn = Hyperkit.Shell.put_minimum_build(Plug.Test.conn(:get, "/"), 12)
      iex> Plug.Conn.get_resp_header(conn, "x-shell-minimum-build")
      ["12"]

  A build is a whole number of 0 or more; anything else raises. A browser
  ignores the header.
  """
  @spec put_minimum_build(Plug.Conn.t(), non_neg_integer()) :: Plug.Conn.t()
  def put_minimum_build(%Plug.Conn{} = conn, build) when is_integer(build) and build >= 0,
    do: Plug.Conn.put_resp_header(conn, "x-shell-minimum-build", Integer.to_string(build))

  def put_minimum_build(%Plug.Conn{}, build) do
    raise ArgumentError, "a minimum build is a whole number of 0 or more, got: #{inspect(build)}"
  end

  @doc "The product named in config (`config :hyperkit, product: ...`), else `\"Hyperkit\"`."
  @spec product() :: String.t()
  def product, do: Application.get_env(:hyperkit, :product, "Hyperkit")

  # The build after `<product>/`, where the product starts the agent or
  # follows a space or bracket: `NotMyAppShell/3` is not `MyAppShell`.
  # A list with the build (digits, possibly empty) when the product is there.
  defp scan(conn_or_socket, product) do
    product = product || product()

    case user_agent(conn_or_socket) do
      agent when is_binary(agent) ->
        pattern = ~r/(?:^|[\s(;])#{Regex.escape(product)}\/(\d*)/

        case Regex.run(pattern, agent, capture: :all_but_first) do
          nil -> []
          captures -> captures
        end

      _ ->
        []
    end
  end
end

defmodule Hyperkit.Shell do
  @moduledoc """
  Whether a request is from the app, and which build of it.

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

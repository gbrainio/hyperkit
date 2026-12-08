defmodule Hyperkit.ShellTest do
  use ExUnit.Case, async: false
  import Plug.Test
  import Plug.Conn

  alias Hyperkit.Shell

  doctest Hyperkit.Shell

  @agent "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 MyAppShell/14"
  @safari "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"

  defp conn(agent), do: conn(:get, "/") |> put_req_header("user-agent", agent)

  test "a request from the app is known by its product, and gives its build" do
    assert Shell.app?(conn(@agent), "MyAppShell")
    assert Shell.build(conn(@agent), "MyAppShell") == 14
  end

  test "a browser, another product, or no user agent is not the app" do
    refute Shell.app?(conn(@safari), "MyAppShell")
    assert Shell.build(conn(@safari), "MyAppShell") == nil
    refute Shell.app?(conn(@agent), "OtherShell")
    refute Shell.app?(conn(:get, "/"), "MyAppShell")
    assert Shell.build(conn(:get, "/"), "MyAppShell") == nil
    refute Shell.app?(nil, "MyAppShell")
  end

  test "a product is matched whole, not as the end of a longer name" do
    refute Shell.app?("Mozilla/5.0 NotMyAppShell/3", "MyAppShell")
    assert Shell.app?("MyAppShell/3", "MyAppShell")
    assert Shell.build("Mozilla/5.0 (MyAppShell/3)", "MyAppShell") == 3
  end

  test "a product with regex characters in its name is taken literally" do
    assert Shell.build("Mozilla/5.0 My.App+/9", "My.App+") == 9
    refute Shell.app?("Mozilla/5.0 MyxApp/9", "My.App")
  end

  test "the app with a build that is not a number is the app, with no build" do
    assert Shell.app?("Mozilla/5.0 MyAppShell/", "MyAppShell")
    assert Shell.build("Mozilla/5.0 MyAppShell/", "MyAppShell") == nil
  end

  test "the product comes from config, else is Hyperkit's default" do
    assert Shell.build("Mozilla/5.0 Hyperkit/2") == 2

    Application.put_env(:hyperkit, :product, "MyAppShell")

    try do
      assert Shell.build(conn(@agent)) == 14
      refute Shell.app?("Mozilla/5.0 Hyperkit/2")
    after
      Application.delete_env(:hyperkit, :product)
    end
  end

  test "a LiveView socket is read by its connect info" do
    socket = %Phoenix.LiveView.Socket{private: %{connect_info: %{user_agent: @agent}}}
    assert Shell.app?(socket, "MyAppShell")
    assert Shell.build(socket, "MyAppShell") == 14

    socket = %Phoenix.LiveView.Socket{private: %{connect_info: %{}}}
    refute Shell.app?(socket, "MyAppShell")
  end

  test "a LiveView's first, disconnected render is read from its request" do
    socket = %Phoenix.LiveView.Socket{private: %{connect_info: conn(@agent)}}
    assert Shell.build(socket, "MyAppShell") == 14
  end
end

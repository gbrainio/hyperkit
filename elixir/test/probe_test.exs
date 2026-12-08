defmodule Hyperkit.ProbeTest do
  use ExUnit.Case, async: true
  import Plug.Test
  import Plug.Conn

  alias Hyperkit.Probe
  alias Hyperkit.Probe.{FileStore, Plug}

  @moduletag :tmp_dir

  defp report(url, extra \\ %{}), do: Map.merge(%{"v" => 1, "url" => url}, extra)

  describe "FileStore" do
    test "keeps a report a line, with who sent it and when", %{tmp_dir: dir} do
      opts = [path: Path.join([dir, "probes", "reports.jsonl"])]

      assert FileStore.put(report("https://example.com/a"), "ada", opts) == :ok
      assert [line] = opts[:path] |> File.read!() |> String.split("\n", trim: true)
      assert %{"v" => 1, "by" => "ada", "received" => received} = Jason.decode!(line)
      assert {:ok, _, 0} = DateTime.from_iso8601(received)
    end

    test "drops anything but a version-1 report, and a large one", %{tmp_dir: dir} do
      opts = [path: Path.join(dir, "reports.jsonl"), max_report: 200]

      assert FileStore.put(%{"v" => 2, "url" => "/a"}, nil, opts) == :error
      assert FileStore.put(%{"url" => "/a"}, nil, opts) == :error

      assert FileStore.put(report("/a", %{"big" => String.duplicate("x", 300)}), nil, opts) ==
               :error

      refute File.exists?(opts[:path])
      assert FileStore.latest(opts) == []
    end

    test "latest is the newest report for each page by its path, newest first",
         %{tmp_dir: dir} do
      opts = [path: Path.join(dir, "reports.jsonl")]

      FileStore.put(report("https://example.com/chat?x=1", %{"n" => 1}), nil, opts)
      FileStore.put(report("https://example.com/list", %{"n" => 2}), nil, opts)
      FileStore.put(report("https://example.com/chat?x=2", %{"n" => 3}), nil, opts)
      File.write!(opts[:path], "not json\n", [:append])

      assert [%{"n" => 3}, %{"n" => 2}] = FileStore.latest(opts)
      assert [%{"n" => 3}] = FileStore.latest(Keyword.put(opts, :lines, 2))
    end

    test "starts the file again past its size, keeping one older file", %{tmp_dir: dir} do
      opts = [path: Path.join(dir, "reports.jsonl"), max_bytes: 100]

      FileStore.put(report("/a", %{"pad" => String.duplicate("x", 100)}), nil, opts)
      FileStore.put(report("/b"), nil, opts)
      old = Path.join(dir, "reports.1.jsonl")
      assert File.read!(old) =~ "/a"
      refute File.read!(opts[:path]) =~ "/a"

      FileStore.put(report("/c", %{"pad" => String.duplicate("x", 100)}), nil, opts)
      FileStore.put(report("/d"), nil, opts)
      refute File.read!(old) =~ "/a"
      assert [%{"url" => "/d"}] = FileStore.latest(opts)
    end

    test "takes its path from config", %{tmp_dir: dir} do
      path = Path.join(dir, "from_config.jsonl")
      Application.put_env(:hyperkit, FileStore, path: path)

      try do
        assert FileStore.put(report("/a"), nil) == :ok
        assert File.exists?(path)
      after
        Application.delete_env(:hyperkit, FileStore)
      end
    end

    test "without a path says so" do
      assert_raise ArgumentError, ~r/needs a :path/, fn -> FileStore.latest([]) end
    end
  end

  describe "Plug" do
    defp plug_opts(dir, extra \\ []) do
      Plug.init([store: {FileStore, path: Path.join(dir, "reports.jsonl")}] ++ extra)
    end

    def who(conn, prefix), do: prefix <> conn.assigns.name

    test "a raw JSON body is kept, with who sent it", %{tmp_dir: dir} do
      opts = plug_opts(dir, who: fn conn -> conn.assigns.name end)

      conn =
        conn(:post, "/", Jason.encode!(report("/a")))
        |> put_req_header("content-type", "application/json")
        |> assign(:name, "ada")
        |> Plug.call(opts)

      assert conn.status == 204
      assert conn.halted

      assert [%{"url" => "/a", "by" => "ada"}] =
               FileStore.latest(path: Path.join(dir, "reports.jsonl"))
    end

    test "a body Plug.Parsers already decoded is kept", %{tmp_dir: dir} do
      opts = plug_opts(dir, who: {__MODULE__, :who, ["by "]})
      parsers = Elixir.Plug.Parsers.init(parsers: [:json], json_decoder: Jason)

      conn =
        conn(:post, "/", Jason.encode!(report("/a")))
        |> put_req_header("content-type", "application/json")
        |> assign(:name, "ada")
        |> Elixir.Plug.Parsers.call(parsers)

      assert conn.body_params["url"] == "/a"
      conn = Plug.call(conn, opts)

      assert conn.status == 204
      assert [%{"by" => "by ada"}] = FileStore.latest(path: Path.join(dir, "reports.jsonl"))
    end

    test "a body that is not a JSON object is refused", %{tmp_dir: dir} do
      opts = plug_opts(dir)
      assert conn(:post, "/", "nope") |> Plug.call(opts) |> Map.get(:status) == 400
      assert conn(:post, "/", "[1]") |> Plug.call(opts) |> Map.get(:status) == 400

      parsers = Elixir.Plug.Parsers.init(parsers: [:json], json_decoder: Jason)

      conn =
        conn(:post, "/", "[1]")
        |> put_req_header("content-type", "application/json")
        |> Elixir.Plug.Parsers.call(parsers)
        |> Plug.call(opts)

      assert conn.status == 400
    end

    test "a report the store drops is answered 422", %{tmp_dir: dir} do
      conn = conn(:post, "/", ~s({"v": 2})) |> Plug.call(plug_opts(dir))
      assert conn.status == 422
    end

    test "GET answers the newest report for each page", %{tmp_dir: dir} do
      opts = plug_opts(dir)
      conn(:post, "/", Jason.encode!(report("/a", %{"n" => 1}))) |> Plug.call(opts)
      conn(:post, "/", Jason.encode!(report("/a", %{"n" => 2}))) |> Plug.call(opts)

      conn = conn(:get, "/") |> Plug.call(opts)
      assert conn.status == 200
      assert [content_type] = get_resp_header(conn, "content-type")
      assert content_type =~ "application/json"
      assert [%{"n" => 2, "by" => nil}] = Jason.decode!(conn.resp_body)
    end

    test "another method is 405, and a path under it 404", %{tmp_dir: dir} do
      opts = plug_opts(dir)
      assert conn(:delete, "/") |> Plug.call(opts) |> Map.get(:status) == 405
      assert conn(:get, "/x") |> Plug.call(opts) |> Map.get(:status) == 404
    end

    test "a store is a module or a module with options" do
      assert Probe.store(FileStore) == {FileStore, []}
      assert Probe.store({FileStore, path: "x"}) == {FileStore, [path: "x"]}
      assert_raise ArgumentError, fn -> Probe.store("x") end
    end
  end

  describe "in a Phoenix router" do
    test "forwarded under a path, with a captured function for who", %{tmp_dir: dir} do
      path = Path.join(dir, "reports.jsonl")
      Application.put_env(:hyperkit, FileStore, path: path)

      try do
        conn =
          conn(:post, "/probe", Jason.encode!(report("/a")))
          |> put_req_header("content-type", "application/json")
          |> Hyperkit.ProbeTest.Router.call(Hyperkit.ProbeTest.Router.init([]))

        assert conn.status == 204
        assert [%{"by" => "router"}] = FileStore.latest(path: path)

        conn = conn(:get, "/probe") |> Hyperkit.ProbeTest.Router.call([])
        assert [%{"url" => "/a"}] = Jason.decode!(conn.resp_body)
      after
        Application.delete_env(:hyperkit, FileStore)
      end
    end
  end
end

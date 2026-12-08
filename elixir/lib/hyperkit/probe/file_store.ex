defmodule Hyperkit.Probe.FileStore do
  @moduledoc """
  Probe reports as lines of a JSON file, one report a line, with who sent it
  (`"by"`) and when it came (`"received"`, ISO 8601, UTC).

  Options, given with the store or in config:

      forward "/probe", Hyperkit.Probe.Plug,
        store: {Hyperkit.Probe.FileStore, path: "tmp/probes/reports.jsonl"}

      # or
      config :hyperkit, Hyperkit.Probe.FileStore, path: "/var/lib/my_app/probes.jsonl"

    * `:path` (required): the file. Its folder is made when the first report
      comes.
    * `:max_bytes`: past this size the file is started again, the old one
      kept as `<name>.1<ext>` (`reports.1.jsonl`), replacing any older one.
      Default 5 MB.
    * `:max_report`: a report whose line is longer than this is dropped.
      Default 200 KB.
    * `:lines`: how many of the newest lines `latest/1` reads. Default 2000.

  Anything but a version-1 report (`"v" => 1`) is dropped: a later version
  may mean other things by the same keys.

  Lines are appended by whichever process takes the request, with no lock.
  A report is one write of one line, well under what the file system appends
  at once, so lines do not interleave. Two rotations at the same moment can
  lose a report, which a log of measurements can afford.
  """
  @behaviour Hyperkit.Probe

  @max_bytes 5_000_000
  @max_report 200_000
  @lines 2000

  @impl true
  def put(report, by, opts \\ [])

  def put(%{"v" => 1} = report, by, opts) do
    opts = options(opts)
    file = file(opts)

    line =
      Jason.encode!(
        Map.merge(report, %{
          "by" => by,
          "received" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
        })
      )

    if byte_size(line) <= Keyword.get(opts, :max_report, @max_report) do
      File.mkdir_p!(Path.dirname(file))
      rotate(file, Keyword.get(opts, :max_bytes, @max_bytes))
      File.write!(file, [line, "\n"], [:append])
      :ok
    else
      :error
    end
  end

  def put(_report, _by, _opts), do: :error

  @impl true
  def latest(opts \\ []) do
    opts = options(opts)

    case File.read(file(opts)) do
      {:ok, text} ->
        text
        |> String.split("\n", trim: true)
        |> Enum.take(-Keyword.get(opts, :lines, @lines))
        |> Enum.flat_map(fn line ->
          case Jason.decode(line) do
            {:ok, %{} = report} -> [report]
            _ -> []
          end
        end)
        |> Enum.reverse()
        |> Enum.uniq_by(&Hyperkit.Probe.page/1)

      _ ->
        []
    end
  end

  @doc "Where the reports are moved when the file is started again: `reports.jsonl` to `reports.1.jsonl`."
  @spec rotated(Path.t()) :: Path.t()
  def rotated(file), do: Path.rootname(file) <> ".1" <> Path.extname(file)

  defp options(opts), do: Keyword.merge(Application.get_env(:hyperkit, __MODULE__, []), opts)

  defp file(opts) do
    Keyword.get(opts, :path) ||
      raise ArgumentError,
            "Hyperkit.Probe.FileStore needs a :path, given with the store or in " <>
              "config :hyperkit, Hyperkit.Probe.FileStore, path: ..."
  end

  defp rotate(file, max_bytes) do
    case File.stat(file) do
      {:ok, %{size: size}} when size > max_bytes -> File.rename(file, rotated(file))
      _ -> :ok
    end
  end
end

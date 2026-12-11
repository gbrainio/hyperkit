defmodule Hyperkit.Images.Sips do
  @moduledoc """
  Resizes with `sips`, which every Mac has. Keeps the picture's format and
  its metadata as they are. Used when ImageMagick is not there.
  """
  @behaviour Hyperkit.Images.Driver

  alias Hyperkit.Images.Driver

  @impl true
  def available?, do: System.find_executable("sips") != nil

  @impl true
  def resize(source, side, dest) when is_integer(side) and side > 0 do
    if Driver.run("sips", ["--resampleWidth", Integer.to_string(side), source, "--out", dest]),
      do: :ok,
      else: :error
  end

  @impl true
  def dimensions(path) do
    case System.cmd("sips", ["-g", "pixelWidth", "-g", "pixelHeight", path],
           stderr_to_stdout: true
         ) do
      {text, 0} ->
        sizes =
          for [key, n] <-
                Regex.scan(~r/pixel(Width|Height):\s*(\d+)/, text, capture: :all_but_first),
              into: %{},
              do: {key, String.to_integer(n)}

        case sizes do
          %{"Width" => w, "Height" => h} -> {:ok, {w, h}}
          _ -> :error
        end

      _ ->
        :error
    end
  rescue
    _ -> :error
  end
end

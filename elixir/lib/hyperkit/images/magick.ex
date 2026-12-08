defmodule Hyperkit.Images.Magick do
  @moduledoc """
  Resizes with ImageMagick: version 7's `magick`, or version 6's `convert`
  and `identify` where that is what the system packages. Turns the picture
  the way its camera held it (`-auto-orient`) and drops its metadata
  (`-strip`). The first choice when it is there.
  """
  @behaviour Hyperkit.Images.Driver

  alias Hyperkit.Images.Driver

  @impl true
  def available?, do: tool(:convert) != nil

  @impl true
  def resize(source, side, dest) when is_integer(side) and side > 0 do
    args = [source <> "[0]", "-auto-orient", "-resize", "#{side}x#{side}>", "-strip", dest]

    case tool(:convert) do
      {program, prefix} -> if Driver.run(program, prefix ++ args), do: :ok, else: :error
      nil -> :error
    end
  end

  @impl true
  def dimensions(path) do
    with {program, prefix} <- tool(:identify),
         {text, 0} <-
           System.cmd(program, prefix ++ ["-format", "%w %h", path <> "[0]"],
             stderr_to_stdout: true
           ),
         [{w, ""}, {h, ""}] <- text |> String.split() |> Enum.map(&Integer.parse/1) do
      {:ok, {w, h}}
    else
      _ -> :error
    end
  rescue
    _ -> :error
  end

  # The program and the arguments before its own: `magick identify ...` in
  # version 7, `identify ...` in version 6.
  defp tool(kind) do
    cond do
      magick = System.find_executable("magick") ->
        {magick, if(kind == :identify, do: ["identify"], else: [])}

      program = System.find_executable(Atom.to_string(kind)) ->
        {program, []}

      true ->
        nil
    end
  end
end

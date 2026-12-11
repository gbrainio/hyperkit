defmodule Hyperkit.Images.Driver do
  @moduledoc """
  What resizes a picture for `Hyperkit.Images`: a program the machine
  already has. `Hyperkit.Images.Magick` (ImageMagick) and
  `Hyperkit.Images.Sips` (macOS's `sips`) come with the package; another is
  a module with these callbacks, named with `driver:` or in config.
  """

  @doc "Whether this driver can run here (its program is on the `PATH`)."
  @callback available?() :: boolean()

  @doc """
  Write a copy of `source` to `dest`, `side` pixels wide (its height in
  proportion), in the format `dest`'s extension names. `dest` is a temporary name:
  `Hyperkit.Images.sized/3` moves it into place.
  """
  @callback resize(source :: Path.t(), side :: pos_integer(), dest :: Path.t()) :: :ok | :error

  @doc "The picture's width and height in pixels (its first frame)."
  @callback dimensions(Path.t()) :: {:ok, {pos_integer(), pos_integer()}} | :error

  @doc false
  # Run a program, true when it exits 0. A missing program is false.
  def run(program, args) do
    match?({_, 0}, System.cmd(program, args, stderr_to_stdout: true))
  rescue
    _ -> false
  end
end

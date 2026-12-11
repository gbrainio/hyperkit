defmodule Hyperkit.Images do
  @moduledoc ~S"""
  A picture at the size the screen needs.

  A page draws a picture a few hundred points wide. A phone's screenshot is
  about 4 megapixels, and a browser decodes every picture it is sent at its
  full size, whatever size it is drawn at. Thirty full-size screenshots in a
  conversation are 120 megapixels to decode and hold, and a phone doing that
  while it scrolls drops frames and draws blank blocks. The probe shows it as
  `dom.megapixels` in the hundreds and as `oversizedImages` (the protocol's
  "How a screen performs"; the `hyperkit-perf` skill, under "Pixels").

  The fix is to serve each picture at the size it is shown: the page names
  the sizes it could use with `srcset`, the browser asks for the one that
  fits, and the server makes that copy once and keeps it.

  ## The page

      <img src={"/files/#{id}?w=960"}
           srcset={Hyperkit.Images.srcset("/files/#{id}")}
           sizes="(max-width: 767px) 100vw, 28rem"
           loading="lazy" decoding="async" alt="...">

  `sizes` says how wide the picture is drawn, in CSS: a full-width picture on
  a phone and 28rem beside a wide window's sidebar, above. A grid's square is
  `sizes="8rem"`. Without `sizes` the browser takes `100vw` and asks for a
  copy as wide as the screen. The browser multiplies by the screen's pixel
  ratio itself: a 390-point phone at 3x asks for the 960 copy for a
  full-width picture.

  ## The server

      def show(conn, %{"id" => id} = params) do
        original = MyApp.Files.path!(id)
        path = Hyperkit.Images.sized(original, Hyperkit.Images.side(params["w"]))

        conn
        |> put_resp_content_type(MIME.from_path(path))
        |> put_resp_header("cache-control", "private, max-age=31536000, immutable")
        |> send_file(200, path)
      end

  `side/2` takes only the sizes on a short list, so a stranger cannot fill
  the disk by asking for every size from 1 to 4000. The cache header suits
  a file that never changes under its address; drop `immutable` if yours do.

  ## What resizes

  A `Hyperkit.Images.Driver`: ImageMagick when it is on the `PATH`,
  else `sips` on a Mac, else nothing, and every picture is served as it is.
  Pin one with `driver:` or in config:

      config :hyperkit, Hyperkit.Images, driver: Hyperkit.Images.Sips
  """

  @drivers [Hyperkit.Images.Magick, Hyperkit.Images.Sips]
  @sides [160, 480, 960]
  @srcset [480, 960]
  @resized ~w(.png .jpg .jpeg)

  @doc """
  The path of a copy of the picture at `path`, at most `side` pixels wide:
  `photo.w480.png` beside `photo.png`.

  Wide, not on its longer side: `srcset`'s `480w` tells the browser the copy
  is 480 pixels wide, and it picks by that. A tall screenshot (a whole page,
  1290 by 8000) bounded on its longer side came out 77 pixels wide, and a
  grid's square or a column's width drew it stretched and blurred, while the
  browser, told it was 480 wide, never asked for more.

  The copy is made the first time it is asked for and kept; later calls
  find it. It is written under a temporary name and moved into place, so a
  request never reads half a copy. PNG stays PNG, so a screenshot keeps its
  edges and anything see-through; JPEG stays JPEG.

  The original path comes back, and nothing is written, when the picture is
  not a PNG or JPEG (by its extension), is no larger than `side` already
  (nothing is made larger), `side` is `nil`, or no driver is there or it
  fails.

  The folder of the original must be writable.

  Options:

    * `:driver`: a `Hyperkit.Images.Driver`, or `nil` for none. Default: the
      config's, else the first one available.
  """
  @spec sized(Path.t(), pos_integer() | nil, keyword()) :: Path.t()
  def sized(path, side, opts \\ [])

  def sized(path, nil, _opts), do: path

  def sized(path, side, opts) when is_integer(side) and side > 0 do
    ext = Path.extname(path)
    small = Path.rootname(path) <> ".w#{side}" <> ext

    cond do
      String.downcase(ext) not in @resized -> path
      File.regular?(small) -> small
      made?(driver(opts), path, side, small) -> small
      true -> path
    end
  end

  @doc """
  The side a request asks for (`?w=480`), when it is on the list of sizes the
  server makes; else `nil`, which `sized/3` serves as the original.

      iex> Hyperkit.Images.side("480")
      480
      iex> Hyperkit.Images.side("481")
      nil
      iex> Hyperkit.Images.side(nil)
      nil

  The default list is `#{inspect(@sides)}`: a picture in a column of text, a
  square in a grid, a row's icon.
  """
  @spec side(String.t() | integer() | nil, [pos_integer()]) :: pos_integer() | nil
  def side(value, sides \\ @sides)

  def side(value, sides) when is_integer(value), do: if(value in sides, do: value)

  def side(value, sides) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} -> side(n, sides)
      _ -> nil
    end
  end

  def side(_value, _sides), do: nil

  @doc """
  A `srcset` asking for the picture at `url` at each side, by the `w` query
  parameter.

      iex> Hyperkit.Images.srcset("/files/7")
      "/files/7?w=480 480w, /files/7?w=960 960w"
      iex> Hyperkit.Images.srcset("/files/7?v=2", [160, 480])
      "/files/7?v=2&w=160 160w, /files/7?v=2&w=480 480w"

  Give the `<img>` a `sizes` too (see the module's docs), and a `src` for
  browsers that do not read `srcset`.
  """
  @spec srcset(String.t(), [pos_integer()]) :: String.t()
  def srcset(url, sides \\ @srcset) do
    joiner = if String.contains?(url, "?"), do: "&", else: "?"
    Enum.map_join(sides, ", ", fn side -> "#{url}#{joiner}w=#{side} #{side}w" end)
  end

  @doc "The driver `sized/3` uses with these options: named, configured, or the first available."
  @spec driver(keyword()) :: module() | nil
  def driver(opts \\ []) do
    config = Application.get_env(:hyperkit, __MODULE__, [])

    cond do
      Keyword.has_key?(opts, :driver) -> opts[:driver]
      Keyword.has_key?(config, :driver) -> config[:driver]
      true -> Enum.find(@drivers, & &1.available?())
    end
  end

  defp made?(nil, _path, _side, _small), do: false

  defp made?(driver, path, side, small) do
    tmp = "#{small}.#{System.unique_integer([:positive])}.part#{Path.extname(small)}"

    try do
      with {:ok, {w, h}} <- driver.dimensions(path),
           true <- is_integer(h) and w > side,
           :ok <- driver.resize(path, side, tmp),
           true <- File.regular?(tmp),
           :ok <- File.rename(tmp, small) do
        true
      else
        _ -> false
      end
    after
      File.rm(tmp)
    end
  end
end

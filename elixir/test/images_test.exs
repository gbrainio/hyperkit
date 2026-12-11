defmodule Hyperkit.ImagesTest do
  use ExUnit.Case, async: true

  alias Hyperkit.Images

  doctest Hyperkit.Images

  @moduletag :tmp_dir

  @none !(Hyperkit.Images.Magick.available?() or Hyperkit.Images.Sips.available?())

  # A grey PNG of the given size, made here: no image file in the repository.
  defp png(w, h) do
    chunk = fn type, data ->
      <<byte_size(data)::32>> <> type <> data <> <<:erlang.crc32(type <> data)::32>>
    end

    rows = :binary.copy(<<0>> <> :binary.copy(<<128>>, w), h)

    <<137, 80, 78, 71, 13, 10, 26, 10>> <>
      chunk.("IHDR", <<w::32, h::32, 8, 0, 0, 0, 0>>) <>
      chunk.("IDAT", :zlib.compress(rows)) <> chunk.("IEND", "")
  end

  defp write(dir, name, bytes) do
    path = Path.join(dir, name)
    File.write!(path, bytes)
    path
  end

  # A driver that is there, for a test of each.
  defp drivers do
    Enum.filter([Images.Magick, Images.Sips], & &1.available?())
  end

  @tag skip: @none
  test "a picture larger than the side asked for is served from a smaller copy, made once",
       %{tmp_dir: dir} do
    for driver <- drivers() do
      original = write(dir, "shot-#{inspect(driver)}.png", png(1600, 900))

      small = Images.sized(original, 480, driver: driver)
      assert small == Path.rootname(original) <> ".w480.png"
      assert driver.dimensions(small) == {:ok, {480, 270}}
      assert <<137, 80, 78, 71, _::binary>> = File.read!(small)

      # Made once: a second ask finds it, without a driver at all.
      %{mtime: made} = File.stat!(small)
      assert Images.sized(original, 480, driver: nil) == small
      assert File.stat!(small).mtime == made

      # Nothing half-written is left beside it.
      assert dir |> File.ls!() |> Enum.filter(&String.contains?(&1, ".part")) == []
    end
  end

  @tag skip: @none
  test "a tall picture is made the side wide, its height in proportion", %{tmp_dir: dir} do
    for driver <- drivers() do
      tall = write(dir, "tall-#{inspect(driver)}.png", png(1200, 6000))
      small = Images.sized(tall, 480, driver: driver)
      assert driver.dimensions(small) == {:ok, {480, 2400}}
    end
  end

  @tag skip: @none
  test "a picture no larger than the side is the picture, and nothing is written",
       %{tmp_dir: dir} do
    for driver <- drivers() do
      tiny = write(dir, "tiny-#{inspect(driver)}.png", png(100, 50))
      assert Images.sized(tiny, 480, driver: driver) == tiny
      refute File.exists?(Path.rootname(tiny) <> ".w480.png")
    end
  end

  @tag skip: @none
  test "each driver reads a picture's size", %{tmp_dir: dir} do
    path = write(dir, "size.png", png(30, 20))
    for driver <- drivers(), do: assert(driver.dimensions(path) == {:ok, {30, 20}})
    for driver <- drivers(), do: assert(driver.dimensions(Path.join(dir, "none.png")) == :error)
  end

  test "only PNG and JPEG are resized; anything else is the original", %{tmp_dir: dir} do
    gif = write(dir, "a.gif", "GIF89a")
    assert Images.sized(gif, 160) == gif
    svg = write(dir, "a.svg", "<svg/>")
    assert Images.sized(svg, 160) == svg
  end

  test "no side, or no driver, is the original", %{tmp_dir: dir} do
    path = write(dir, "a.png", png(800, 800))
    assert Images.sized(path, nil) == path
    assert Images.sized(path, 160, driver: nil) == path
    refute File.exists?(Path.join(dir, "a.w160.png"))
  end

  test "a picture a driver cannot read is the original", %{tmp_dir: dir} do
    path = write(dir, "broken.png", "not a png")

    for driver <- drivers() do
      assert Images.sized(path, 160, driver: driver) == path
    end

    assert dir |> File.ls!() |> Enum.sort() == ["broken.png"]
  end

  test "a side is taken only from the list" do
    assert Images.side("160") == 160
    assert Images.side(960) == 960
    assert Images.side("4000") == nil
    assert Images.side("480px") == nil
    assert Images.side("300", [300]) == 300
  end

  test "the driver is the one named, else the configured one, else the first there" do
    assert Images.driver(driver: Images.Sips) == Images.Sips
    assert Images.driver(driver: nil) == nil
    assert Images.driver() == List.first(drivers())
  end
end

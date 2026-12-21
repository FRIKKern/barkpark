defmodule Barkpark.Media.ProbeDimensionsTest do
  @moduledoc """
  task-19d58b8926a7e8eb (#23291): every ready image records width and height,
  and probing a large original reads a bounded window of it, never the whole
  file.

  Found on gyl: 16 ready uploads had no size (14 JPEG, 1 TIFF, 1 SVG), and
  rotated JPEGs recorded the raw pixel size. The header parser knew PNG, JPEG,
  GIF and WebP, read only the first 512 KB (a JPEG whose metadata segments run
  past that has its frame header out of reach), ignored EXIF orientation, and
  did not parse TIFF or SVG at all. It also read the WHOLE file into memory
  first, so a 300 MB upload cost 300 MB of RAM twice (sniff, then probe).

  `async: false`: the memory test samples the node-wide binary allocator.
  """
  use ExUnit.Case, async: false

  alias Barkpark.Media.Probe

  defp tmp_file!(iodata) do
    path = Path.join(System.tmp_dir!(), "probe-dim-#{System.unique_integer([:positive])}")
    File.write!(path, iodata)
    on_exit(fn -> File.rm(path) end)
    path
  end

  # ── TIFF ──────────────────────────────────────────────────────────────────

  # A TIFF with its first IFD placed `gap` bytes after the header: TIFF writers
  # put the IFD after the pixel data, so in a large file it is far past any
  # leading window.
  defp tiff(endian, w, h, opts \\ []) do
    gap = Keyword.get(opts, :gap, 0)
    ifd_offset = 8 + gap

    entries =
      [{256, 4, w}, {257, 3, h}] ++
        if o = opts[:orientation], do: [{274, 3, o}], else: []

    ifd = [u16(length(entries), endian), Enum.map(entries, &entry(&1, endian)), u32(0, endian)]
    order = if endian == :little, do: "II", else: "MM"

    [order, u16(42, endian), u32(ifd_offset, endian), :binary.copy(<<0>>, gap), ifd]
  end

  defp entry({tag, 3, v}, e), do: [u16(tag, e), u16(3, e), u32(1, e), u16(v, e), <<0, 0>>]
  defp entry({tag, 4, v}, e), do: [u16(tag, e), u16(4, e), u32(1, e), u32(v, e)]

  defp u16(v, :little), do: <<v::16-little>>
  defp u16(v, :big), do: <<v::16-big>>
  defp u32(v, :little), do: <<v::32-little>>
  defp u32(v, :big), do: <<v::32-big>>

  describe "TIFF" do
    test "reads width and height from a little-endian IFD" do
      path = tmp_file!(tiff(:little, 4000, 3000))
      assert {:ok, %{width: 4000, height: 3000}} = Probe.probe(path, "image/tiff")
    end

    test "reads a big-endian IFD, sniffed by magic with no MIME" do
      path = tmp_file!(tiff(:big, 1200, 900))
      assert {:ok, %{width: 1200, height: 900}} = Probe.probe(path, "application/octet-stream")
    end

    test "reads an IFD that sits past the first 512 KB" do
      path = tmp_file!(tiff(:little, 640, 480, gap: 2_000_000))
      assert {:ok, %{width: 640, height: 480}} = Probe.probe(path, "image/tiff")
    end

    test "an orientation of 6 reports the size as the viewer sees it" do
      path = tmp_file!(tiff(:little, 640, 480, orientation: 6))
      assert {:ok, %{width: 480, height: 640}} = Probe.probe(path, "image/tiff")
    end

    test "a truncated or hostile IFD fails cleanly" do
      assert {:error, _} = Probe.probe(tmp_file!(<<"II", 42::16-little>>), "image/tiff")

      huge_count = [<<"II", 42::16-little, 8::32-little>>, <<65_535::16-little>>]
      assert {:error, _} = Probe.probe(tmp_file!(huge_count), "image/tiff")

      past_eof = <<"II", 42::16-little, 4_000_000_000::32-little>>
      assert {:error, _} = Probe.probe(tmp_file!(past_eof), "image/tiff")
    end
  end

  # ── SVG ───────────────────────────────────────────────────────────────────

  describe "SVG" do
    test "reads the root element's width and height" do
      svg =
        ~s(<?xml version="1.0"?>\n<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80px"><rect stroke-width="3" width="5" height="5"/></svg>)

      path = tmp_file!(svg)

      assert {:ok, %{width: 120, height: 80}} = Probe.probe(path, "image/svg+xml")
      # Sniffed from the bytes when the stored type says nothing.
      assert {:ok, %{width: 120, height: 80}} = Probe.probe(path, "application/octet-stream")
    end

    test "falls back to the viewBox when width and height are absent or relative" do
      only_viewbox = ~s(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 480"></svg>)
      assert {:ok, %{width: 640, height: 480}} = Probe.probe(tmp_file!(only_viewbox), nil)

      percent =
        ~s(<svg width="100%" height="100%" viewBox="0,0,1024.4,767.6" xmlns="http://www.w3.org/2000/svg"/>)

      assert {:ok, %{width: 1024, height: 768}} = Probe.probe(tmp_file!(percent), nil)
    end

    test "an SVG with no usable size is an error, not a zero" do
      bare = ~s(<svg xmlns="http://www.w3.org/2000/svg"><circle r="4"/></svg>)
      assert {:error, _} = Probe.probe(tmp_file!(bare), "image/svg+xml")
    end

    test "attributes in any case, quote style or none, and an XML prologue" do
      svg = ~s(<?xml version="1.0"?>\n<SVG  WIDTH='10PX'\n height=20 xmlns="x">)
      assert {:ok, %{width: 10, height: 20}} = Probe.probe(tmp_file!(svg), "image/svg+xml")

      # `<svgfoo` is not the root; a later `<svg` is.
      svg = ~s(<svgfoo width="1" height="1"/><svg viewBox="0 0 7 9"/>)
      assert {:ok, %{width: 7, height: 9}} = Probe.probe(tmp_file!(svg), "image/svg+xml")
    end

    test "an <svg> inside an XML comment is not the root" do
      svg = ~s(<!-- <svg width="10" height="10"> -->\n<svg width="30" height="40"/>)
      assert {:ok, %{width: 30, height: 40}} = Probe.probe(tmp_file!(svg), "image/svg+xml")
    end

    test "a > inside a quoted attribute value does not end the open tag" do
      svg = ~s(<svg data-label="a>b" data-x='c>d' width="30" height="40"/>)
      assert {:ok, %{width: 30, height: 40}} = Probe.probe(tmp_file!(svg), "image/svg+xml")
    end

    # R1 P2: no backtracking regex. Each of these is refused after one walk
    # over the 512 KB head.
    test "malformed SVG is refused quickly" do
      cases = [
        String.duplicate("<svg ", 100_000),
        "<svg width=\"" <> String.duplicate("1", 400_000),
        "<svg " <> String.duplicate(~s(width="1.1.1.1 ), 20_000) <> ">",
        "<svg viewBox=\"" <> String.duplicate("1 ", 200_000) <> "\">",
        "<svg " <> String.duplicate("=", 400_000) <> ">",
        ~s(<svg width="1e999" height="1e999">),
        ~s(<svg width="-5" height="0" viewBox="0 0 -1 x">),
        String.duplicate("<s", 200_000)
      ]

      for svg <- cases do
        path = tmp_file!(svg)
        {micros, result} = :timer.tc(fn -> Probe.probe(path, "image/svg+xml") end)
        assert {:error, _} = result
        assert micros < 1_000_000, "#{byte_size(svg)}-byte case took #{micros} µs"
      end
    end
  end

  # ── JPEG ──────────────────────────────────────────────────────────────────

  defp sof0(w, h), do: <<0xFF, 0xC0, 17::16, 8, h::16, w::16, 3, 0::72>>

  defp app(marker, payload), do: [<<0xFF, marker, byte_size(payload) + 2::16>>, payload]

  defp exif_orientation(o) do
    tiff = IO.iodata_to_binary(tiff_orientation_only(o))
    app(0xE1, "Exif\0\0" <> tiff)
  end

  defp tiff_orientation_only(o),
    do: [
      "II",
      u16(42, :little),
      u32(8, :little),
      u16(1, :little),
      entry({274, 3, o}, :little),
      u32(0, :little)
    ]

  describe "JPEG" do
    test "finds the frame header behind more than 512 KB of metadata segments" do
      icc = :binary.copy("i", 65_000)
      segments = for _ <- 1..10, do: app(0xE2, icc)
      path = tmp_file!([<<0xFF, 0xD8>>, segments, sof0(1600, 1200), <<0xFF, 0xD9>>])

      assert File.stat!(path).size > 512_000
      assert {:ok, %{width: 1600, height: 1200}} = Probe.probe(path, "image/jpeg")
    end

    test "EXIF orientation 6 (rotated 90°) swaps width and height" do
      path = tmp_file!([<<0xFF, 0xD8>>, exif_orientation(6), sof0(400, 300), <<0xFF, 0xD9>>])
      assert {:ok, %{width: 300, height: 400}} = Probe.probe(path, "image/jpeg")
    end

    test "a later XMP APP1 segment keeps the EXIF orientation" do
      xmp = app(0xE1, "http://ns.adobe.com/xap/1.0/\0<x:xmpmeta/>")

      path =
        tmp_file!([<<0xFF, 0xD8>>, exif_orientation(6), xmp, sof0(400, 300), <<0xFF, 0xD9>>])

      assert {:ok, %{width: 300, height: 400}} = Probe.probe(path, "image/jpeg")
    end

    test "an out-of-range EXIF orientation does not block a later valid one" do
      for bad <- [0, 9] do
        path =
          tmp_file!([
            <<0xFF, 0xD8>>,
            exif_orientation(bad),
            exif_orientation(6),
            sof0(400, 300),
            <<0xFF, 0xD9>>
          ])

        assert {:ok, %{width: 300, height: 400}} = Probe.probe(path, "image/jpeg")
      end
    end

    test "EXIF orientation 1 and 3 keep the raw size" do
      for o <- [1, 3] do
        path = tmp_file!([<<0xFF, 0xD8>>, exif_orientation(o), sof0(400, 300), <<0xFF, 0xD9>>])
        assert {:ok, %{width: 400, height: 300}} = Probe.probe(path, "image/jpeg")
      end
    end

    test "fill bytes before a marker are skipped" do
      path = tmp_file!([<<0xFF, 0xD8, 0xFF, 0xFF, 0xFF>>, sof0(10, 20)])
      assert {:ok, %{width: 10, height: 20}} = Probe.probe(path, "image/jpeg")
    end
  end

  # ── Bounded reads ─────────────────────────────────────────────────────────

  # The largest growth of the node's binary allocator while `fun` runs,
  # sampled every millisecond by a separate process.
  defp peak_binary_growth(fun) do
    parent = self()
    base = :erlang.memory(:binary)
    sampler = spawn_link(fn -> sample(parent, base, 0) end)
    result = fun.()
    send(sampler, :stop)

    receive do
      {:peak, peak} -> {result, peak}
    end
  end

  defp sample(parent, base, peak) do
    peak = max(peak, :erlang.memory(:binary) - base)

    receive do
      :stop -> send(parent, {:peak, peak})
    after
      1 -> sample(parent, base, peak)
    end
  end

  test "sniffing and probing a 300 MB file read a bounded window, not the file" do
    size = 300_000_000
    whole = IO.iodata_to_binary(tiff(:little, 20_000, 15_000))
    tail = binary_part(whole, 8, byte_size(whole) - 8)
    ifd_offset = size - byte_size(tail)
    path = Path.join(System.tmp_dir!(), "probe-300mb-#{System.unique_integer([:positive])}.tif")
    on_exit(fn -> File.rm(path) end)

    # Sparse: the header at 0 and the IFD at the very end, nothing between.
    {:ok, fd} = :file.open(String.to_charlist(path), [:write, :raw, :binary])
    :ok = :file.pwrite(fd, 0, <<"II", 42::16-little, ifd_offset::32-little>>)
    :ok = :file.pwrite(fd, ifd_offset, tail)
    :ok = :file.close(fd)
    assert File.stat!(path).size == size

    :erlang.garbage_collect()

    {{mime, probed}, peak} =
      peak_binary_growth(fn ->
        mime = Probe.sniff_mime(path, "application/octet-stream")
        {mime, Probe.probe(path, mime)}
      end)

    assert peak < 32_000_000,
           "sniff + probe of a #{size}-byte file grew binary memory by #{peak} bytes"

    assert mime == "image/tiff"
    assert {:ok, %{width: 20_000, height: 15_000}} = probed
  end
end

defmodule Barkpark.Media.Probe do
  @moduledoc """
  Extracts dimensions from uploaded images via binary parsing: PNG, JPEG, GIF,
  WebP, TIFF and SVG.

  Works without libvips so probe + API metadata stay available everywhere;
  renditions use `Image` separately.

  Every read is bounded: the first 512 KB of the file, plus small positioned
  reads for a JPEG segment or a TIFF IFD that sits past them. A 300 MB upload
  is never read whole (task-19d58b8926a7e8eb). Width and height are the size
  as a viewer sees it: EXIF orientation 5 to 8 (a quarter turn) swaps them.
  """

  @type result :: %{
          width: pos_integer(),
          height: pos_integer(),
          exif: map()
        }

  @prefix_bytes 512_000

  # TIFF tags (also the EXIF IFD0 inside a JPEG's APP1 segment).
  @tiff_width 256
  @tiff_height 257
  @tiff_orientation 274
  @tiff_max_entries 4096

  @doc "Probe a file on disk. Returns `{:error, :unsupported}` for unknown types."
  @spec probe(String.t(), String.t() | nil) :: {:ok, result()} | {:error, term()}
  def probe(path, mime_type \\ nil) when is_binary(path) do
    mime = mime_type || MIME.from_path(path)

    with_blob(path, fn fd ->
      with {:ok, bin} <- read_head(fd),
           {:ok, {w, h}} <- dimensions(bin, mime, reader(fd, bin)) do
        {:ok, %{width: w, height: h, exif: %{}}}
      end
    end)
  end

  # `path` is the on-disk blob path the media pipeline just wrote (or the
  # `%Plug.Upload{}` temp file); callers pass a storage key that the blobstore
  # resolves, never client text. Inline rather than a line-pinned
  # `.sobelow-skips` row (fingerprints shift).
  # sobelow_skip ["Traversal.FileModule"]
  defp with_blob(path, fun) do
    case File.open(path, [:read, :binary, :raw], fun) do
      {:ok, result} -> result
      {:error, _} = error -> error
    end
  end

  defp read_head(fd) do
    case :file.read(fd, @prefix_bytes) do
      {:ok, bin} -> {:ok, bin}
      :eof -> {:error, :empty}
      {:error, _} = error -> error
    end
  end

  # `read.(pos, len)` answers up to `len` bytes at `pos`: from the head when it
  # holds them, else one positioned read. Short (or empty) past the end.
  defp reader(fd, head) do
    fn pos, len ->
      if pos + len <= byte_size(head) do
        binary_part(head, pos, len)
      else
        case :file.pread(fd, pos, len) do
          {:ok, bin} -> bin
          _ -> ""
        end
      end
    end
  end

  defp dimensions(bin, mime, read) do
    cond do
      String.starts_with?(mime, "image/png") or match_png?(bin) ->
        png_dimensions(bin)

      String.starts_with?(mime, "image/jpeg") or match_jpeg?(bin) ->
        jpeg_dimensions(read)

      String.starts_with?(mime, "image/gif") or match_gif?(bin) ->
        gif_dimensions(bin)

      String.starts_with?(mime, "image/webp") or match_webp?(bin) ->
        webp_dimensions(bin)

      String.starts_with?(mime, "image/tiff") or match_tiff?(bin) ->
        tiff_dimensions(read)

      String.starts_with?(mime, "image/svg+xml") or text_magic(bin) == "image/svg+xml" ->
        svg_dimensions(bin)

      true ->
        {:error, :unsupported}
    end
  end

  defp match_png?(<<137, 80, 78, 71, _::binary>>), do: true
  defp match_png?(_), do: false

  defp match_jpeg?(<<255, 216, _::binary>>), do: true
  defp match_jpeg?(_), do: false

  defp match_gif?(<<"GIF", _::binary>>), do: true
  defp match_gif?(_), do: false

  defp match_webp?(<<"RIFF", _::32, "WEBP", _::binary>>), do: true
  defp match_webp?(_), do: false

  defp match_tiff?(<<"II", 42, 0, _::binary>>), do: true
  defp match_tiff?(<<"MM", 0, 42, _::binary>>), do: true
  defp match_tiff?(_), do: false

  defp png_dimensions(<<137, 80, 78, 71, 13, 10, 26, 10, _::32, "IHDR", w::32, h::32, _::binary>>) do
    {:ok, {w, h}}
  end

  defp png_dimensions(_), do: {:error, :invalid_png}

  defp gif_dimensions(<<"GIF", _::24, w::16-little, h::16-little, _::binary>>) do
    {:ok, {w, h}}
  end

  defp gif_dimensions(_), do: {:error, :invalid_gif}

  # ── JPEG ──
  #
  # Walks the marker segments from the start of the file by their lengths, so
  # a frame header behind more than 512 KB of ICC, XMP or Photoshop segments
  # is still reached (one positioned read per segment past the head). EXIF
  # orientation is read from an APP1 segment on the way. The step cap bounds
  # a file of fill bytes or garbage.
  @jpeg_sof [0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF]
  @jpeg_max_steps 600_000

  defp jpeg_dimensions(read) do
    case jpeg_scan(read, 0, nil, 0) do
      {w, h, orientation} -> {:ok, orient({w, h}, orientation)}
      nil -> {:error, :invalid_jpeg}
    end
  end

  defp jpeg_scan(_read, _pos, _orientation, steps) when steps > @jpeg_max_steps, do: nil

  defp jpeg_scan(read, pos, orientation, steps) do
    case read.(pos, 2) do
      # A fill byte before a marker.
      <<0xFF, 0xFF>> ->
        jpeg_scan(read, pos + 1, orientation, steps + 1)

      # Standalone markers (TEM, RST0-7, SOI) carry no length segment.
      <<0xFF, m>> when m == 0x01 or m in 0xD0..0xD8 ->
        jpeg_scan(read, pos + 2, orientation, steps + 1)

      # EOI or start of scan: no frame header came before the image data.
      <<0xFF, m>> when m in [0xD9, 0xDA] ->
        nil

      <<0xFF, m>> when m in @jpeg_sof ->
        case read.(pos + 5, 4) do
          <<h::16, w::16>> -> {w, h, orientation}
          _ -> nil
        end

      <<0xFF, m>> ->
        case read.(pos + 2, 2) do
          <<len::16>> when len >= 2 ->
            # The first EXIF orientation holds: a later APP1 (XMP, say) is
            # not EXIF and must not reset it.
            orientation =
              if m == 0xE1,
                do: orientation || exif_orientation(read.(pos + 4, len - 2)),
                else: orientation

            jpeg_scan(read, pos + 2 + len, orientation, steps + 1)

          _ ->
            nil
        end

      # Garbage between segments: resync byte by byte, inside the head only.
      <<_, _>> when pos < @prefix_bytes ->
        jpeg_scan(read, pos + 1, orientation, steps + 1)

      _ ->
        nil
    end
  end

  defp exif_orientation(<<"Exif", 0, 0, tiff::binary>>) do
    case tiff_tags(&slice(tiff, &1, &2), [@tiff_orientation]) do
      {:ok, %{@tiff_orientation => o}} when o in 1..8 -> o
      _ -> nil
    end
  end

  defp exif_orientation(_), do: nil

  defp slice(bin, pos, len) when pos >= 0 and pos < byte_size(bin),
    do: binary_part(bin, pos, min(len, byte_size(bin) - pos))

  defp slice(_bin, _pos, _len), do: ""

  # Orientations 5 to 8 turn the image a quarter: the viewer sees it h x w.
  defp orient({w, h}, orientation) when orientation in 5..8, do: {h, w}
  defp orient(size, _orientation), do: size

  # ── TIFF ──
  #
  # The first IFD's ImageWidth, ImageLength and Orientation. TIFF writers often
  # put the IFD after the pixel data, so it is read where the header points,
  # with at most @tiff_max_entries entries (12 bytes each).
  defp tiff_dimensions(read) do
    case tiff_tags(read, [@tiff_width, @tiff_height, @tiff_orientation]) do
      {:ok, %{@tiff_width => w, @tiff_height => h} = tags} ->
        {:ok, orient({w, h}, tags[@tiff_orientation])}

      _ ->
        {:error, :invalid_tiff}
    end
  end

  defp tiff_tags(read, wanted) do
    with {:ok, endian, ifd} <- tiff_header(read.(0, 8)),
         <<count::binary-2>> <- read.(ifd, 2),
         count when count in 1..@tiff_max_entries <- :binary.decode_unsigned(count, endian),
         entries when byte_size(entries) == count * 12 <- read.(ifd + 2, count * 12) do
      tags =
        for <<tag::binary-2, type::binary-2, _n::binary-4, value::binary-4 <- entries>>,
            tag = :binary.decode_unsigned(tag, endian),
            tag in wanted,
            value = tiff_value(:binary.decode_unsigned(type, endian), value, endian),
            value != nil,
            into: %{},
            do: {tag, value}

      {:ok, tags}
    else
      _ -> :error
    end
  end

  defp tiff_header(<<"II", 42, 0, ifd::32-little>>), do: {:ok, :little, ifd}
  defp tiff_header(<<"MM", 0, 42, ifd::32-big>>), do: {:ok, :big, ifd}
  defp tiff_header(_), do: :error

  # SHORT (3) sits in the first two bytes of the value field, LONG (4) fills it.
  defp tiff_value(3, <<v::binary-2, _::binary>>, endian), do: :binary.decode_unsigned(v, endian)
  defp tiff_value(4, v, endian), do: :binary.decode_unsigned(v, endian)
  defp tiff_value(_type, _value, _endian), do: nil

  # ── SVG ──
  #
  # The root element's `width` and `height` when both are plain numbers or
  # pixels, else its `viewBox` size. No regex: the open tag is found with
  # `:binary.match/3`, cut at its first `>` (at most @svg_tag_bytes in), and
  # its attributes are read in one pass. Each step consumes input, so a
  # malformed file costs one walk over the head. An SVG with neither size is
  # an error, never a zero.
  @svg_tag_bytes 16_384
  @svg_max_side 2_147_483_647

  defp svg_dimensions(bin) do
    with {:ok, tag} <- svg_open_tag(bin, 0),
         {w, h} when w > 0 and h > 0 <- svg_size(svg_attrs(tag, %{})) do
      {:ok, {w, h}}
    else
      _ -> {:error, :invalid_svg}
    end
  end

  # The first `<svg` (any case) followed by whitespace, `>` or `/`, outside
  # `<!-- ... -->` comments.
  defp svg_open_tag(bin, from) do
    case :binary.match(bin, ["<s", "<S", "<!--"], scope: {from, byte_size(bin) - from}) do
      {pos, 4} ->
        case :binary.match(bin, "-->", scope: {pos + 4, byte_size(bin) - pos - 4}) do
          {end_pos, 3} -> svg_open_tag(bin, end_pos + 3)
          :nomatch -> :error
        end

      {pos, 2} ->
        rest = binary_part(bin, pos + 1, byte_size(bin) - pos - 1)

        case rest do
          <<s, v, g, c, _::binary>>
          when s in [?s, ?S] and v in [?v, ?V] and g in [?g, ?G] and
                 c in [?\s, ?\t, ?\r, ?\n, ?>, ?/] ->
            svg_tag_body(binary_part(rest, 3, byte_size(rest) - 3))

          _ ->
            svg_open_tag(bin, pos + 2)
        end

      :nomatch ->
        :error
    end
  end

  defp svg_tag_body(rest) do
    window = binary_part(rest, 0, min(byte_size(rest), @svg_tag_bytes))

    case svg_tag_end(window, 0, nil) do
      nil -> :error
      end_pos -> {:ok, binary_part(window, 0, end_pos)}
    end
  end

  # Offset of the first `>` outside a quoted attribute value.
  defp svg_tag_end(window, i, quote) do
    case window do
      <<_::binary-size(i), c, _::binary>> ->
        cond do
          quote == nil and c == ?> -> i
          quote == nil and c in [?", ?'] -> svg_tag_end(window, i + 1, c)
          c == quote -> svg_tag_end(window, i + 1, nil)
          true -> svg_tag_end(window, i + 1, quote)
        end

      _ ->
        nil
    end
  end

  # Attributes as a map of lower-cased name => raw value; the first of a
  # repeated name wins. Anything that is not `name`, `name=value`,
  # `name="value"` or `name='value'` is skipped one byte at a time.
  defp svg_attrs(<<c, rest::binary>>, acc) when c in [?\s, ?\t, ?\r, ?\n, ?/],
    do: svg_attrs(rest, acc)

  defp svg_attrs(<<>>, acc), do: acc

  defp svg_attrs(bin, acc) do
    case svg_name(bin, 0) do
      0 ->
        <<_, rest::binary>> = bin
        svg_attrs(rest, acc)

      n ->
        <<name::binary-size(n), rest::binary>> = bin
        {value, rest} = svg_value(skip_ws(rest))
        svg_attrs(rest, Map.put_new(acc, String.downcase(name), value))
    end
  end

  defp svg_name(bin, n) do
    case bin do
      <<_::binary-size(n), c, _::binary>> when c not in [?\s, ?\t, ?\r, ?\n, ?/, ?=, ?", ?'] ->
        svg_name(bin, n + 1)

      _ ->
        n
    end
  end

  defp svg_value(<<?=, rest::binary>>) do
    case skip_ws(rest) do
      <<q, quoted::binary>> when q in [?", ?'] ->
        case :binary.split(quoted, <<q>>) do
          [value, rest] -> {value, rest}
          [_unterminated] -> {nil, ""}
        end

      unquoted ->
        n = svg_name(unquoted, 0)
        <<value::binary-size(n), rest::binary>> = unquoted
        {value, rest}
    end
  end

  defp svg_value(rest), do: {nil, rest}

  defp skip_ws(<<c, rest::binary>>) when c in [?\s, ?\t, ?\r, ?\n], do: skip_ws(rest)
  defp skip_ws(bin), do: bin

  defp svg_size(attrs) do
    with w when w > 0 <- svg_length(attrs["width"]),
         h when h > 0 <- svg_length(attrs["height"]) do
      {w, h}
    else
      _ -> svg_viewbox(attrs["viewbox"])
    end
  end

  # A plain number, or one in `px`. `%`, `em` and friends are not a size.
  defp svg_length(value) when is_binary(value) do
    value = String.trim(value)

    value =
      case String.downcase(value) do
        "px" ->
          ""

        lower ->
          if String.ends_with?(lower, "px"),
            do: binary_part(value, 0, byte_size(value) - 2),
            else: value
      end

    svg_number(String.trim_trailing(value))
  end

  defp svg_length(_), do: 0

  defp svg_viewbox(value) when is_binary(value) do
    case String.split(value, [" ", ",", "\t", "\r", "\n"], trim: true) do
      [_x, _y, w, h] -> {svg_number(w), svg_number(h)}
      _ -> nil
    end
  end

  defp svg_viewbox(_), do: nil

  # A non-negative decimal of at most 32 bytes, rounded; anything else is 0.
  defp svg_number(text) when byte_size(text) in 1..32 do
    text = if String.starts_with?(text, "."), do: "0" <> text, else: text

    case Float.parse(text) do
      {n, ""} when n > 0 and n <= @svg_max_side -> round(n)
      _ -> 0
    end
  rescue
    ArgumentError -> 0
  end

  defp svg_number(_), do: 0

  defp webp_dimensions(
         <<"RIFF", _::32, "WEBP", "VP8X", _::32, _flags::8, _reserved::24, w24::24-little,
           h24::24-little, _::binary>>
       ) do
    {:ok, {w24 + 1, h24 + 1}}
  end

  defp webp_dimensions(
         <<"RIFF", _::32, "WEBP", "VP8 ", _::32, _tag::24, 0x9D, 0x01, 0x2A, w::16-little,
           h::16-little, _::binary>>
       ) do
    {:ok, {Bitwise.band(w, 0x3FFF), Bitwise.band(h, 0x3FFF)}}
  end

  defp webp_dimensions(<<"RIFF", _::32, "WEBP", "VP8L", _::32, 0x2F, bits::32-little, _::binary>>) do
    {:ok, {Bitwise.band(bits, 0x3FFF) + 1, Bitwise.band(Bitwise.bsr(bits, 14), 0x3FFF) + 1}}
  end

  defp webp_dimensions(_), do: {:error, :invalid_webp}

  # ── content sniffing (task-57ee9fff4aae9217, finding #4) ───────────────────
  #
  # WHY THIS LIVES HERE AND NOT IN A DEPENDENCY. `api/mix.lock` carries no
  # sniffing library (`file_info`, `mimetype`, `gen_magic` — none are present),
  # and `gen_magic` would pull a libmagic NIF onto every build host to answer a
  # question a 40-line table already answers. This module was ALREADY the magic
  # byte reader for the four raster formats; the table below is the same
  # technique widened to the container formats media actually ingests.
  #
  # DELIBERATELY CONSERVATIVE — it is a FALLBACK CHAIN, not a replacement.
  # `sniff_mime/2` returns the caller's `fallback` (in practice
  # `MIME.from_path/1`) for every byte pattern it does not positively
  # recognise, so an unrecognised upload keeps exactly the type it got before
  # this existed. ZIP-family containers (`PK\x03\x04` — docx/xlsx/epub/jar)
  # are deliberately NOT sniffed: the magic is shared by a dozen types the
  # extension distinguishes better.
  #
  # THE CLIENT'S HEADER IS STILL NEVER READ. Sniffing reads the BYTES the
  # client uploaded, so the stored-XSS defence documented in
  # `Barkpark.Media.upload/3` is untouched — a lying multipart `content_type`
  # still cannot set the persisted mime. It gets STRICTLY STRONGER: a hostile
  # SVG named `pixel.png` used to be persisted as `image/png`; the bytes now
  # give it away, `image/svg+xml` is returned, and
  # `MediaFile.neutralize_dangerous_mime/1` collapses it at write exactly as it
  # collapses an honestly-named `.svg`.
  @sniff_bytes 1024

  @doc """
  Sniff a file's real MIME from its leading bytes, falling back to `fallback`
  when the content is not positively recognised.

  `fallback` is what the caller would have used on its own — normally
  `MIME.from_path/1` on the client filename. Passing `nil` yields `nil` for
  unrecognised content.

  This exists because a filename is not evidence: Gyldendal's 816 source
  assets were all named `remote.axd` by an old .NET image handler, so the
  extension-derived type was `application/octet-stream` for real PNGs and JPEGs
  and 515 uploads were unrenderable.
  """
  @spec sniff_mime(String.t(), String.t() | nil) :: String.t() | nil
  def sniff_mime(path, fallback \\ nil) when is_binary(path) do
    # Reuses `with_blob/2` — this module's ONE file opener — rather than
    # opening the file a second way, so there is one `Traversal.FileModule`
    # site, reviewed inline. The head read is bounded (512 KB); the sniff
    # needs only the leading @sniff_bytes of it.
    case with_blob(path, &read_head/1) do
      {:ok, bin} ->
        sniff_bytes(binary_part(bin, 0, min(byte_size(bin), @sniff_bytes))) || fallback

      _ ->
        fallback
    end
  end

  @doc """
  The pure half of `sniff_mime/2`: a MIME for a leading-bytes binary, or `nil`
  when nothing in the table matches. Public so the table can be tested without
  touching disk.
  """
  @spec sniff_bytes(binary()) :: String.t() | nil
  def sniff_bytes(bin) when is_binary(bin) do
    binary_magic(bin) || text_magic(bin)
  end

  def sniff_bytes(_), do: nil

  # Images
  defp binary_magic(<<137, 80, 78, 71, 13, 10, 26, 10, _::binary>>), do: "image/png"
  defp binary_magic(<<255, 216, 255, _::binary>>), do: "image/jpeg"
  defp binary_magic(<<"GIF87a", _::binary>>), do: "image/gif"
  defp binary_magic(<<"GIF89a", _::binary>>), do: "image/gif"
  defp binary_magic(<<"RIFF", _::32, "WEBP", _::binary>>), do: "image/webp"
  defp binary_magic(<<"RIFF", _::32, "WAVE", _::binary>>), do: "audio/wav"
  defp binary_magic(<<"BM", _::binary-size(12), _::binary>>), do: "image/bmp"
  defp binary_magic(<<0x49, 0x49, 0x2A, 0x00, _::binary>>), do: "image/tiff"
  defp binary_magic(<<0x4D, 0x4D, 0x00, 0x2A, _::binary>>), do: "image/tiff"
  defp binary_magic(<<"%PDF-", _::binary>>), do: "application/pdf"

  # ISO-BMFF containers: the brand lives in the `ftyp` box at offset 4.
  defp binary_magic(<<_::32, "ftyp", brand::binary-size(4), _::binary>>), do: ftyp_mime(brand)

  # Other containers
  defp binary_magic(<<0x1A, 0x45, 0xDF, 0xA3, _::binary>>), do: "video/webm"
  defp binary_magic(<<"OggS", _::binary>>), do: "audio/ogg"
  defp binary_magic(<<"fLaC", _::binary>>), do: "audio/flac"
  defp binary_magic(<<"ID3", _::binary>>), do: "audio/mpeg"

  defp binary_magic(<<255, second, _::binary>>) when second in [0xFB, 0xF3, 0xF2, 0xE3],
    do: "audio/mpeg"

  defp binary_magic(_), do: nil

  defp ftyp_mime("avif"), do: "image/avif"
  defp ftyp_mime("avis"), do: "image/avif"
  defp ftyp_mime("heic"), do: "image/heic"
  defp ftyp_mime("heix"), do: "image/heic"
  defp ftyp_mime("heif"), do: "image/heif"
  defp ftyp_mime("mif1"), do: "image/heif"
  defp ftyp_mime("qt  "), do: "video/quicktime"
  defp ftyp_mime(_), do: "video/mp4"

  # TEXT-SHAPED MARKUP, sniffed LAST and on purpose: these are the types
  # `MediaFile.dangerous_mime?/1` neutralizes, so recognising them can only
  # DOWNGRADE what gets persisted, never upgrade it. Leading whitespace and a
  # UTF-8 BOM are skipped, and an XML prologue is looked THROUGH — an SVG's
  # root element is what decides, not the `<?xml` that may precede it.
  defp text_magic(bin) do
    head = bin |> strip_bom() |> String.slice(0, @sniff_bytes) |> String.downcase()

    cond do
      not String.printable?(head, 16) -> nil
      String.contains?(head, "<svg") -> "image/svg+xml"
      String.starts_with?(String.trim_leading(head), "<!doctype html") -> "text/html"
      String.starts_with?(String.trim_leading(head), "<html") -> "text/html"
      true -> nil
    end
  end

  defp strip_bom(<<0xEF, 0xBB, 0xBF, rest::binary>>), do: rest
  defp strip_bom(bin), do: bin
end

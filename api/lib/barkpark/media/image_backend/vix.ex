defmodule Barkpark.Media.ImageBackend.Vix do
  @moduledoc """
  libvips rendition backend (via the `:image` dep). Canonical on
  macOS/Linux/Docker. The pipeline — open, aspect-preserving thumbnail, optional
  centered text watermark, write at quality — is the original `Renditions` code,
  moved behind `Barkpark.Media.ImageBackend` unchanged.

  `Image.*` resolves at runtime; on a host without the `:image` dep (e.g. native
  Windows, where this backend is never selected) these calls are simply never
  reached.

  ## Resource-exhaustion posture (decompression bombs)

  Unlike the ImageMagick CLI backend — which fully decodes into RAM and so is
  bounded here by an explicit `-limit memory/map/time` plus an OTP deadline —
  libvips processes images as a demand-driven pipeline of small scanline
  regions, never materialising the full uncompressed raster. A pixel-count bomb
  therefore cannot pin RAM the way it can under ImageMagick, and every call runs
  in-process (no shell-out to bound). libvips also honours its own global caps
  (`VIPS_MAX_MEM`, `VIPS_DISC_THRESHOLD`) if set — so this backend is
  bomb-RESISTANT by streaming.

  On top of that streaming resistance we carry an explicit **pre-decode
  ceiling** for defense-in-depth — the twin of Magick's `-limit memory 256MiB`.
  The MECHANISM differs: libvips exposes no per-call memory limit, so this is an
  IN-PROCESS header guard (`guard_dimensions/1`), NOT a CLI `-limit`. `Image.open`
  reports the declared raster dimensions lazily from the header (~1ms even on a
  50000² bomb — it never decodes), and `Image.thumbnail` is ALSO lazy, so the
  guard cannot lean on a later stage failing: it inspects `width * height *
  bands` (estimated 8-bit decode bytes) between open and thumbnail and rejects up
  front with `{:error, :vix_dimensions_exceeded}` when that exceeds the ceiling.
  The ceiling mirrors Magick's 256MiB and is overridable per-env via
  `config :barkpark, Barkpark.Media.ImageBackend.Vix, max_decode_bytes: N`.
  """
  @behaviour Barkpark.Media.ImageBackend

  alias Barkpark.Media.Transform

  require Logger

  # The `:image` dep is OPTIONAL by construction (api/mix.exs image_dep/0):
  # absent on native Windows by default and under BARKPARK_SKIP_IMAGE=1 (the
  # mix-test CI lane, which never executes a vips-reaching test — they are
  # `:requires_vips`-tagged and default-excluded). `available?/0` is the
  # runtime guard: no `Image.*` call is reachable when the module is missing,
  # as the moduledoc records. Without this directive the compiler's
  # undefined-module warning turns `mix compile --warnings-as-errors` red on
  # every image-less host, which is exactly the supported configuration.
  @compile {:no_warn_undefined,
            [Image, Image.Text, Image.Blurhash, Vix.Vips.Image, Vix.Vips.Operation]}

  # Explicit pre-decode raster ceiling, mirroring Magick's `-limit memory 256MiB`
  # so BOTH backends fail closed on the same class of decompression bomb. This is
  # the estimated fully-decoded size (one byte per 8-bit sample); libvips never
  # materialises it, but the guard rejects absurd declared dimensions before the
  # pipeline is built. Overridable per-env for tests via
  # `config :barkpark, __MODULE__, max_decode_bytes: N`.
  @default_max_decode_bytes 256 * 1024 * 1024

  @impl true
  def available?, do: Code.ensure_loaded?(Image)

  # A named preset is a fixed transform plan: `render/4` builds the plan and
  # runs it through `transform/4`, so presets and URL-parameter transforms share
  # one pipeline. Without `:crop` a preset is `fit=clip` inside its box (the
  # libvips `thumbnail` default this backend always used); with `:crop`
  # (`og`'s `:attention`) it is `fit=crop` with that smart-crop mode.
  @impl true
  def render(src, dest, spec, watermark) do
    transform(src, dest, preset_plan(spec), watermark)
  end

  @impl true
  def transform(src, dest, plan, watermark) do
    # A TIFF or HEIF source meets its caps first, so one past them is refused
    # naming the cap, before the general decode ceiling answers.
    with {:ok, image} <- Image.open(src),
         {:ok, source} <- pipeline_source(src, image),
         :ok <- guard_dimensions(image),
         {src_w, src_h} = oriented_size(image),
         geometry = Transform.geometry(plan, src_w, src_h),
         {:ok, image} <- shape(source, geometry),
         {:ok, image} <- crop(image, geometry.crop),
         {:ok, image} <- alpha_for_bg(image, Map.get(plan, :bg), plan.fm),
         {:ok, image} <- pad(image, geometry.pad, Map.get(plan, :bg)),
         {:ok, image} <- effects(image, plan),
         {:ok, stamped} <- maybe_watermark(image, watermark) do
      write_image(stamped, dest, plan)
    end
  end

  @impl true
  def avif?, do: avif_supported?()

  # Sanity's asset metadata (task-fd05a9327034f89c), read from a ≤ 128 px
  # thumbnail: node-vibrant, which Sanity uses, samples a 1/5 downscale, and
  # neither the palette nor the blurhash needs more. EXIF and location come
  # from the original's header, and only when asked for (`opts[:meta]`, the
  # field's `options.metadata`).
  @analyze_size 128

  @impl true
  def analyze(src, opts) do
    meta = Keyword.get(opts, :meta, [])

    with {:ok, image} <- Image.open(src),
         :ok <- source_limits(src, image),
         :ok <- guard_dimensions(image),
         {:ok, small} <- Image.thumbnail(src, @analyze_size),
         # In memory: the thumbnail streams from a sequential load, and the
         # pixels, the alpha check and the blurhash each read it again.
         {:ok, small} <- Vix.Vips.Image.copy_memory(small),
         {:ok, srgb} <- Image.to_colorspace(small, :srgb),
         {:ok, pixels} <- Vix.Vips.Image.write_to_binary(srgb) do
      has_alpha = Image.has_alpha?(srgb)

      %{
        has_alpha: has_alpha,
        is_opaque: not has_alpha or opaque?(srgb),
        blur_hash: blur_hash(srgb),
        thumb_hash: thumb_hash(src),
        palette: Barkpark.Media.Palette.from_pixels(pixels, Image.bands(srgb))
      }
      |> maybe_put(:exif, "exif" in meta && exif(image))
      |> maybe_put(:location, "location" in meta && location(image))
      |> then(&{:ok, &1})
    end
  rescue
    e -> {:error, {:analyze_failed, Exception.message(e)}}
  end

  # Width and height as the viewer sees them, read from the header only: what
  # upload records for a format `Barkpark.Media.Probe` does not parse (TIFF,
  # AVIF, HEIC).
  @impl true
  def header(src) do
    with {:ok, image} <- Image.open(src) do
      {w, h} = oriented_size(image)
      {:ok, %{width: w, height: h}}
    end
  rescue
    e -> {:error, {:header_failed, Exception.message(e)}}
  end

  # ── Untrusted TIFF, AVIF and HEIC originals ──
  #
  # A TIFF or HEIF file can declare a huge image or many pages. Before any
  # pixel is decoded, the header's size and the file's bytes are held to
  # these caps; past one the source is `{:not_transformable, limit}`. Within
  # them the pipeline reads the first page only (the loaders' default), with
  # sequential access and fail-on-error. PNG, JPEG, GIF and WebP keep the
  # pipeline they had.
  @max_source_side 12_000
  @max_source_pixels 60_000_000
  @max_source_bytes 100_000_000
  @legacy_loaders ~w(jpegload pngload gifload webpload)

  @doc "`:ok`, or `{:error, {:not_transformable, limit}}` naming the cap a source breaks."
  @spec check_source_limits(non_neg_integer(), non_neg_integer(), non_neg_integer()) ::
          :ok | {:error, {:not_transformable, String.t()}}
  def check_source_limits(width, height, bytes) do
    cond do
      bytes > @max_source_bytes -> {:error, {:not_transformable, "source over 100 MB"}}
      max(width, height) > @max_source_side -> too_large("12000 px on a side")
      width * height > @max_source_pixels -> too_large("60 megapixels")
      true -> :ok
    end
  end

  defp too_large(limit), do: {:error, {:not_transformable, "source over #{limit}"}}

  defp source_limits(src, image) do
    if limited_source?(image), do: check_file(src, image), else: :ok
  end

  # A path for the formats the pipeline always took; for any other loader,
  # the checked image reopened sequential and fail-on-error.
  defp pipeline_source(src, image) do
    if limited_source?(image) do
      with :ok <- check_file(src, image),
           do: Image.open(src, access: :sequential, fail_on: :error)
    else
      {:ok, src}
    end
  end

  # `src` is the original's local path, from `Blobstore.ensure_local/1` in
  # `Renditions` and `Processing`; no request data reaches it. The stat reads
  # the size only.
  defp check_file(src, image) do
    case File.stat(src) do
      {:ok, %File.Stat{size: bytes}} ->
        check_source_limits(Image.width(image), Image.height(image), bytes)

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Fails closed: a loader this module cannot name is held to the caps.
  defp limited_source?(image) do
    case Vix.Vips.Image.header_value(image, "vips-loader") do
      {:ok, loader} when is_binary(loader) -> not String.starts_with?(loader, @legacy_loaders)
      _ -> true
    end
  end

  @doc """
  Whether this node's libvips decodes HEIC (HEVC in HEIF). The precompiled
  libvips decodes AV1 only, so it is probed once per node and cached: a 16 x 16
  HEVC image is written and read back. A build that decodes HEVC but cannot
  encode it reads as false, which keeps HEIC not_transformable there.
  """
  @impl true
  def heic?, do: probe_once(:heic?, &heic_round_trip?/0)

  defp heic_round_trip? do
    {:ok, img} = Image.new(16, 16)
    {:ok, bin} = Vix.Vips.Image.write_to_buffer(img, ".heic[compression=hevc]")
    {:ok, back} = Vix.Vips.Image.new_from_buffer(bin)
    match?({:ok, _}, Vix.Vips.Image.write_to_binary(back))
  rescue
    _ -> false
  catch
    _, _ -> false
  end

  defp probe_once(key, probe) do
    case :persistent_term.get({__MODULE__, key}, :unknown) do
      :unknown ->
        result = probe.()
        :persistent_term.put({__MODULE__, key}, result)
        result

      cached ->
        cached
    end
  end

  # Sanity's thumbHash: the hash of the image thumbnailed to fit 100 x 100, as
  # 8-bit sRGBA. Nil when the pixels are not that shape (a 16-bit source, say)
  # rather than a wrong hash.
  defp thumb_hash(src) do
    with {:ok, small} <- Image.thumbnail(src, 100),
         {:ok, srgb} <- Image.to_colorspace(small, :srgb),
         {:ok, rgba} <-
           if(Image.has_alpha?(srgb), do: {:ok, srgb}, else: Image.add_alpha(srgb, 255)),
         {:ok, bin} <- Vix.Vips.Image.write_to_binary(rgba),
         {w, h} = {Image.width(rgba), Image.height(rgba)},
         true <- byte_size(bin) == w * h * 4 do
      bin |> then(&Barkpark.Media.ThumbHash.encode(w, h, &1)) |> Base.encode64()
    else
      _ -> nil
    end
  end

  # Opaque when no pixel's alpha is below full.
  defp opaque?(image) do
    {_rgb, alpha} = Image.split_alpha(image)
    {lowest, _where} = Vix.Vips.Operation.min!(alpha)
    lowest >= 255
  end

  # Sanity's blurhash uses 5 × 4 components on a landscape image (its own hashes
  # start with "V"); the long side keeps the 5.
  defp blur_hash(image) do
    {x, y} = if Image.width(image) >= Image.height(image), do: {5, 4}, else: {4, 5}
    {:ok, flat} = Image.flatten(image)

    case Image.Blurhash.encode(flat, x_components: x, y_components: y) do
      {:ok, hash} -> hash
      _ -> nil
    end
  end

  # Sanity's `sanity.imageExifMetadata`: the EXIF tags, PascalCase, scalars only.
  defp exif(image) do
    case Image.exif(image) do
      {:ok, exif} ->
        exif
        |> Map.drop([:gps])
        |> Enum.flat_map(fn
          {:exif, %{} = inner} -> Map.to_list(inner)
          pair -> [pair]
        end)
        |> Enum.filter(fn {_k, v} -> is_number(v) or (is_binary(v) and String.valid?(v)) end)
        |> Map.new(fn {k, v} -> {Macro.camelize(to_string(k)), v} end)
        |> Map.put("_type", "sanity.imageExifMetadata")

      _ ->
        nil
    end
  end

  # Sanity's `geopoint` from the EXIF GPS block, when it has one.
  defp location(image) do
    with {:ok, %{gps: %{gps_latitude: [_, _, _] = lat, gps_longitude: [_, _, _] = lng} = gps}} <-
           Image.exif(image) do
      %{
        "_type" => "geopoint",
        "lat" => degrees(lat, gps.gps_latitude_ref in ["S", "s"]),
        "lng" => degrees(lng, gps.gps_longitude_ref in ["W", "w"])
      }
      |> maybe_put("alt", is_number(Map.get(gps, :gps_altitude)) && Map.get(gps, :gps_altitude))
    else
      _ -> nil
    end
  end

  defp degrees([d, m, s], negative?) do
    value = d + m / 60 + s / 3600
    Float.round(if(negative?, do: -value, else: value) * 1.0, 6)
  end

  defp maybe_put(map, _key, value) when value in [nil, false], do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  @doc false
  def preset_plan(spec) do
    {fit, crop} =
      case Map.get(spec, :crop) do
        nil -> {"clip", []}
        mode -> {"crop", [to_string(mode)]}
      end

    %{
      w: spec.max_width,
      h: spec.max_height,
      fit: fit,
      crop: crop,
      rect: nil,
      fp: nil,
      fm: spec.format,
      auto_format: false,
      q: spec.quality
    }
  end

  # Width and height as the viewer sees them: EXIF orientations 5-8 swap the
  # axes, and every later step works on the auto-rotated image.
  defp oriented_size(image) do
    case Vix.Vips.Image.header_value(image, "orientation") do
      {:ok, o} when o in 5..8 -> {Image.height(image), Image.width(image)}
      _ -> {Image.width(image), Image.height(image)}
    end
  end

  # `shape/2` applies rect, resize and any smart crop; `crop/2` then cuts a
  # plain box. Without a rect, libvips `thumbnail` loads from the PATH, which
  # shrinks a JPEG while decoding it (much faster than decode-then-resize) and
  # auto-rotates. libvips' smart crop runs inside `thumbnail` too: a separate
  # `smartcrop` over a sequentially loaded JPEG fails with "out of order read".
  defp shape(src, %{rect: nil, crop: {:smart, mode, w, h}}),
    do: smart_thumbnail(src, mode, w, h)

  defp shape(src, %{rect: nil, resize: {w, h}}),
    do: Image.thumbnail(src, w, height: h, resize: :force)

  defp shape(src, %{rect: rect, resize: resize, crop: crop}) do
    with {:ok, image} <- random_access(src),
         {:ok, rotated} <- Image.autorotate(image) |> unwrap_rotate(),
         {:ok, cut} <- cut_rect(rotated, rect) do
      case {resize, crop} do
        {_, {:smart, mode, w, h}} -> smart_thumbnail(cut, mode, w, h)
        {nil, _} -> {:ok, cut}
        {{rw, rh}, _} -> Image.thumbnail(cut, rw, height: rh, resize: :force)
      end
    end
  end

  # A path opens for random access; a TIFF or HEIF source arrives already
  # opened (`pipeline_source/2`).
  defp random_access(src) when is_binary(src), do: Image.open(src, access: :random)
  defp random_access(image), do: {:ok, image}

  defp cut_rect(image, nil), do: {:ok, image}
  defp cut_rect(image, {x, y, w, h}), do: Image.crop(image, x, y, w, h)

  defp smart_thumbnail(src_or_image, mode, w, h) do
    crop = if mode == "entropy", do: :entropy, else: :attention
    Image.thumbnail(src_or_image, w, height: h, crop: crop)
  end

  defp unwrap_rotate({:ok, {image, _flags}}), do: {:ok, image}
  # A struct pattern would require the optional Vix module at compile time.
  # Keep the same runtime type check on hosts that do not carry that dependency.
  defp unwrap_rotate({:ok, image}) when is_struct(image, Vix.Vips.Image), do: {:ok, image}
  defp unwrap_rotate(error), do: error

  defp crop(image, nil), do: {:ok, image}
  defp crop(image, {:smart, _mode, _w, _h}), do: {:ok, image}

  defp crop(image, {left, top, w, h}) do
    Image.crop(
      image,
      left,
      top,
      min(w, Image.width(image) - left),
      min(h, Image.height(image) - top)
    )
  end

  defp pad(image, nil, _bg), do: {:ok, image}

  defp pad(image, {w, h}, bg) do
    x = div(max(w - Image.width(image), 0), 2)
    y = div(max(h - Image.height(image), 0), 2)
    embed(image, x, y, w, h, bg)
  end

  # A translucent `bg` keeps its alpha where the format can hold one (not
  # JPEG), as on Sanity's CDN: the image gets an opaque alpha band first.
  defp alpha_for_bg(image, {_r, _g, _b, a}, fm) when a < 255 and fm in ["png", "webp", "avif"] do
    if Image.has_alpha?(image), do: {:ok, image}, else: Image.add_alpha(image, 255)
  end

  defp alpha_for_bg(image, _bg, _fm), do: {:ok, image}

  # `bg` ({r, g, b, a}) for the fill; white without one. An image without an
  # alpha band takes the colour's RGB only.
  defp embed(image, x, y, w, h, bg) do
    background =
      case {bg, Image.bands(image)} do
        {nil, bands} -> List.duplicate(255, bands)
        {{r, g, b, a}, 4} -> [r, g, b, Transform.fill_alpha(a)]
        {{r, g, b, _a}, 3} -> [r, g, b]
        {{r, g, b, a}, 2} -> [round((r + g + b) / 3), Transform.fill_alpha(a)]
        {{r, g, b, _a}, bands} -> List.duplicate(round((r + g + b) / 3), bands)
      end

    Vix.Vips.Operation.embed(image, x, y, w, h,
      extend: :VIPS_EXTEND_BACKGROUND,
      background: background
    )
  end

  # task-e1512b7d39b345c2: `@sanity/image-url`'s effects, on the output-sized
  # image (cheap there): padding, flip, orientation, invert, grayscale, blur.
  # `or` turns the finished image, so `w`/`h` name the box before the turn.
  defp effects(image, plan) do
    p = Transform.padding(plan, Image.width(image), Image.height(image))

    with {:ok, image} <- sharpened(image, Map.get(plan, :sharp)),
         {:ok, image} <- padded(image, p, Map.get(plan, :bg)),
         {:ok, image} <- flipped(image, Map.get(plan, :flip)),
         {:ok, image} <- turned(image, Map.get(plan, :orient, 0)),
         {:ok, image} <- turn_cropped(image, Transform.turn_crop?(plan)),
         {:ok, image} <- inverted(image, Map.get(plan, :invert, false)),
         {:ok, image} <- grayed(image, Map.get(plan, :gray, false)) do
      blurred(image, Map.get(plan, :blur))
    end
  end

  # An unsharp mask over the edges only (`x1: 0`, `m2: 2`), as fitted to
  # Sanity's `sharp` (`Transform.sharp_sigma/1`). libvips sharpens in LabS; an
  # alpha band is set aside and put back.
  defp sharpened(image, nil), do: {:ok, image}

  defp sharpened(image, sharp) do
    opts = [sigma: Transform.sharp_sigma(sharp), x1: 0.0, m2: 2.0]

    if Image.has_alpha?(image) do
      {rgb, alpha} = Image.split_alpha(image)

      with {:ok, sharp_rgb} <- Vix.Vips.Operation.sharpen(rgb, opts),
           {:ok, sharp_rgb} <- Vix.Vips.Operation.cast(sharp_rgb, Vix.Vips.Image.format(rgb)),
           do: Image.add_alpha(sharp_rgb, alpha)
    else
      with {:ok, out} <- Vix.Vips.Operation.sharpen(image, opts),
           do: Vix.Vips.Operation.cast(out, Vix.Vips.Image.format(image))
    end
  end

  defp padded(image, p, _bg) when p in [nil, 0], do: {:ok, image}

  defp padded(image, p, bg),
    do: embed(image, p, p, Image.width(image) + 2 * p, Image.height(image) + 2 * p, bg)

  defp flipped(image, nil), do: {:ok, image}
  defp flipped(image, "h"), do: Image.flip(image, :horizontal)
  defp flipped(image, "v"), do: Image.flip(image, :vertical)

  defp flipped(image, "hv") do
    with {:ok, image} <- Image.flip(image, :horizontal), do: Image.flip(image, :vertical)
  end

  defp turned(image, 0), do: {:ok, image}

  defp turned(image, deg) do
    angle = %{90 => :VIPS_ANGLE_D90, 180 => :VIPS_ANGLE_D180, 270 => :VIPS_ANGLE_D270}
    Vix.Vips.Operation.rot(image, Map.fetch!(angle, deg))
  end

  defp turn_cropped(image, false), do: {:ok, image}

  defp turn_cropped(image, true) do
    {w, h} = {Image.width(image), Image.height(image)}
    side = min(w, h)
    Vix.Vips.Operation.extract_area(image, div(w - side, 2), div(h - side, 2), side, side)
  end

  defp inverted(image, false), do: {:ok, image}

  # Colour bands only: an alpha band keeps its transparency.
  defp inverted(image, true) do
    if Image.has_alpha?(image) do
      {color, alpha} = Image.split_alpha(image)

      with {:ok, color} <- Vix.Vips.Operation.invert(color),
           do: Image.add_alpha(color, alpha)
    else
      Vix.Vips.Operation.invert(image)
    end
  end

  defp grayed(image, false), do: {:ok, image}
  defp grayed(image, true), do: Image.to_colorspace(image, :bw)

  # imgix's 0 to 2000 scale, approximated as a Gaussian of sigma blur / 10 px
  # on the output image. Past sigma 10 the image is shrunk until the blur is
  # sigma 10, blurred and scaled back: the same look, at a cost that does not
  # grow with the radius (a direct sigma 200 on a 4096 px image took 6 s).
  defp blurred(image, nil), do: {:ok, image}

  defp blurred(image, blur) when blur / 10 <= 10,
    do: Vix.Vips.Operation.gaussblur(image, max(blur / 10, 0.3))

  defp blurred(image, blur) do
    {w, h} = {Image.width(image), Image.height(image)}
    scale = max(10 / (blur / 10), 2 / min(w, h))

    with {:ok, small} <- Vix.Vips.Operation.resize(image, scale),
         {:ok, soft} <- Vix.Vips.Operation.gaussblur(small, 10.0) do
      Vix.Vips.Operation.resize(soft, w / Image.width(soft), vscale: h / Image.height(soft))
    end
  end

  # Reject a decompression bomb BEFORE the (lazy) thumbnail pipeline is built.
  # `Image.{width,height,bands}` read the already-parsed header (no decode), so
  # this is cheap even on a 50000² input. The atom-tagged error tuple flows
  # untouched through `Renditions.generate/6` (which matches `{:error, reason}`).
  defp guard_dimensions(image) do
    estimated_bytes = Image.width(image) * Image.height(image) * Image.bands(image)

    if estimated_bytes > max_decode_bytes() do
      {:error, :vix_dimensions_exceeded}
    else
      :ok
    end
  end

  defp max_decode_bytes,
    do: Keyword.get(config(), :max_decode_bytes, @default_max_decode_bytes)

  defp config, do: Application.get_env(:barkpark, __MODULE__, [])

  defp maybe_watermark(image, profile) when profile in [nil, "", "none"], do: {:ok, image}

  defp maybe_watermark(image, profile) when profile in ["draft", "editorial"] do
    label = watermark_label(profile)

    # `Image.Text.text/2` takes no RGBA fill and no `background_color` option:
    # both answered `{:error, "Invalid option ..."}`, so every watermarked
    # transform and rendition failed and answered 404 (task-c9fb2c2087dbba4d).
    # White text on the default transparent background, with its alpha band
    # scaled to 35%, gives the same translucent label.
    with {:ok, text_layer} <-
           Image.Text.text(label,
             font_size: watermark_font_size(image),
             text_fill_color: :white
           ),
         {text, alpha} = Image.split_alpha(text_layer),
         {:ok, faded_alpha} <- Image.Math.multiply(alpha, 0.35),
         {:ok, text_layer} <- Image.add_alpha(text, faded_alpha),
         {:ok, watermarked} <- Image.compose(image, text_layer, x: :center, y: :middle) do
      {:ok, watermarked}
    else
      {:error, _} = error -> error
      _ -> {:ok, image}
    end
  end

  defp maybe_watermark(image, _profile), do: {:ok, image}

  defp watermark_label("draft"), do: "DRAFT"
  defp watermark_label("editorial"), do: "EDITORIAL USE ONLY"
  defp watermark_label(_), do: "DRAFT"

  defp watermark_font_size(image) do
    min(Image.width(image), Image.height(image))
    |> div(12)
    |> max(18)
  end

  # `fm` picks the encoder; the caller already gave `dest` the matching
  # extension. Every output drops EXIF, XMP and IPTC, which also keeps camera
  # GPS tags off public derivatives, and keeps an ICC profile so a wide-gamut
  # photo keeps its colours. `Image.write/3`'s `strip_metadata` dropped
  # nothing: it sends libvips `strip`, which 8.15 replaced with `keep`. A JPEG
  # gets optimised Huffman tables, as Sanity's CDN writes it: the same pixels
  # in about 40% fewer bytes (8,460 to 5,203 B, Sanity's size to the byte, for
  # the e2e-local 640x400 fixture at q 75).
  defp write_image(image, dest, plan) do
    Elixir.Vix.Vips.Image.write_to_file(image, dest, saver_options(plan.fm, plan.q))
  end

  @doc "The libvips saver options `transform/4` writes a format and URL `q` with."
  @spec saver_options(String.t(), pos_integer()) :: keyword()
  def saver_options("png", _q), do: [keep: [:VIPS_FOREIGN_KEEP_ICC]]
  def saver_options("webp", q), do: [Q: q, keep: [:VIPS_FOREIGN_KEEP_ICC]]

  def saver_options("avif", q) do
    [
      Q: Transform.avif_quality(q),
      effort: Transform.avif_effort(),
      compression: :VIPS_FOREIGN_HEIF_COMPRESSION_AV1,
      keep: [:VIPS_FOREIGN_KEEP_ICC]
    ]
  end

  def saver_options(_jpg, q), do: [Q: q, "optimize-coding": true, keep: [:VIPS_FOREIGN_KEEP_ICC]]

  @doc """
  The `Image.write/3` options for a format and URL `q`.

  AVIF sets its effort and quality explicitly. Left to libvips, heifsave runs
  at effort 4 with `q` passed 1:1 to the AV1 quantizer: on a 2-core ARM box
  that took 15 to 43 s per 1200 px image, and the files came out larger than
  WebP at the same `q`. `Transform.avif_effort/0` (default 1) and
  `Transform.avif_quality/1` set both. `Image` takes effort as 1 to 10 and
  passes `effort - 1` to libvips, hence the `+ 1`.
  """
  @spec write_options(String.t(), pos_integer()) :: keyword()
  def write_options("png", _q), do: [suffix: ".png", strip_metadata: true]
  def write_options("webp", q), do: [suffix: ".webp", quality: q, strip_metadata: true]

  def write_options("avif", q) do
    [
      suffix: ".avif",
      quality: Transform.avif_quality(q),
      effort: Transform.avif_effort() + 1,
      strip_metadata: true
    ]
  end

  def write_options(_jpg, q), do: [suffix: ".jpg", quality: q, strip_metadata: true]

  @doc """
  AVIF encode time on this node in milliseconds per output megapixel, or nil
  when this node cannot encode AVIF.

  `config :barkpark, #{inspect(__MODULE__)}, avif_ms_per_megapixel: N` sets it.
  Otherwise the first call encodes a 512 x 512 test image of blurred noise
  over gradients twice with the AVIF write options, keeps the faster run and
  caches the result for the life of the node. Noise is slower to encode than
  most photos, so the estimate leans towards WebP.
  """
  @impl true
  @spec avif_ms_per_megapixel() :: number() | nil
  def avif_ms_per_megapixel do
    case Keyword.get(config(), :avif_ms_per_megapixel) do
      n when is_number(n) and n > 0 -> n
      _ -> measured_avif_cost()
    end
  end

  defp measured_avif_cost do
    case :persistent_term.get({__MODULE__, :avif_ms_per_mp}, :unknown) do
      :unknown ->
        cost = if avif_supported?(), do: probe_avif_cost(), else: nil
        :persistent_term.put({__MODULE__, :avif_ms_per_mp}, cost)
        cost

      cached ->
        cached
    end
  end

  @probe_side 512

  defp probe_avif_cost do
    alias Vix.Vips.Operation, as: Op
    n = @probe_side

    with {:ok, noise} <- Op.gaussnoise(n, n, sigma: 48.0, mean: 128.0),
         {:ok, noise} <- Op.gaussblur(noise, 1.2),
         {:ok, xyz} <- Op.xyz(n, n),
         {:ok, x} <- Op.extract_band(xyz, 0),
         {:ok, y} <- Op.extract_band(xyz, 1),
         {:ok, r} <- Op.linear(x, [255.0 / n], [0.0]),
         {:ok, b} <- Op.linear(y, [255.0 / n], [0.0]),
         {:ok, r} <- Op.add(r, noise),
         {:ok, b} <- Op.add(b, noise),
         {:ok, rgb} <- Op.bandjoin([r, noise, b]),
         {:ok, rgb} <- Op.cast(rgb, :VIPS_FORMAT_UCHAR),
         {:ok, rgb} <- Vix.Vips.Image.copy_memory(rgb) do
      opts = write_options("avif", 75)

      ms =
        for _ <- 1..2 do
          {us, {:ok, _}} = :timer.tc(fn -> Image.write(rgb, :memory, opts) end)
          us / 1000
        end
        |> Enum.min()

      cost = Float.round(ms / (n * n / 1_000_000), 1)
      Logger.info("Barkpark.Media.ImageBackend.Vix: AVIF encode cost #{cost} ms per megapixel")
      cost
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  # AVIF needs libvips built with libheif and an AV1 encoder. The precompiled
  # libvips that ships with vix may lack one; probe once per node and cache.
  defp avif_supported? do
    case :persistent_term.get({__MODULE__, :avif?}, :unknown) do
      :unknown ->
        supported =
          try do
            {:ok, img} = Image.new(2, 2)
            match?({:ok, _}, Image.write(img, :memory, suffix: ".avif"))
          rescue
            _ -> false
          end

        :persistent_term.put({__MODULE__, :avif?}, supported)
        supported

      cached ->
        cached
    end
  end
end

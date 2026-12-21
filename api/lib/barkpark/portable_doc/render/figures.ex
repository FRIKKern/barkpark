defmodule Barkpark.PortableDoc.Render.Figures do
  @moduledoc """
  Standalone figure / code-block / divider HTML emission for the PortableDoc
  render engine — the `_raw` escape-hatch markup that must reach the DOM
  byte-exact (Mermaid's `pre.mermaid` selector, the asciinema mount point).

  Extracted verbatim from `Barkpark.PortableDoc.Render` (module location only —
  NO logic change). These helpers are leaf string emitters — they depend only
  on `Render.Util` (escape / safe_url) and the mono-font constant. The generic
  `figure_html` (which recurses through compose_block + walk) stays in the
  Compose family, not here. Output is byte-identical to the pre-split engine.
  """

  import Barkpark.PortableDoc.Render.Util, only: [escape_attr: 1, escape_html: 1, safe_url: 1]
  alias Barkpark.PortableDoc.Render.Chrome

  @font_mono Barkpark.PortableDoc.Render.Palettes.font_mono()

  # ── article block HTML emission (code / section divider) ───────────────────

  # A single styled `<pre>` code block for article mode: monospace, a set-in
  # `--paper-bg-deep` slab on the `--paper-bg` page, padding, and horizontal
  # scroll on overflow. No left bar: the 3px terracotta reading-accent bar was
  # drawn while the page and the slab shared one colour (bulldocs painted the
  # body with --paper-bg-deep) and the bar was all that marked a code block; the
  # reader now stands on --paper-bg, the slab itself is the mark, and the rule
  # ladder already carries evidence (task-ddb1e0ab09a62466, lead taste ruling).
  # The value is HTML-escaped (the `<pre>` shows source verbatim, so no Mermaid
  # `pre.mermaid` selector concern here).
  # LINE EMPHASIS (pe-bl-code-emphasis): the second argument is the NORMALIZED
  # range list `Compose.code_emphasis/1` produced — `[{from, to, tone}]`, 1-based
  # inclusive, tone already narrowed to the closed vocabulary
  # (comment / offending / fixed), malformed ranges already dropped. An EMPTY
  # list takes the legacy path: the whole value escaped into the `<pre>` in one
  # piece, byte-identical to before the field existed. That is why the split is
  # on the list being empty and not on the key being present — a block whose
  # every range is malformed must render like a block with no `emphasis` at all,
  # and the fixture (api/test/support/fixtures/code-block-emphasis-parity.json)
  # asserts exactly that. The class is `bp-code-em bp-code-em--<tone>`, painted
  # in paper-surface.css off the existing `--bp-tone-*` pairs; the tone reaching
  # the class name came from a closed vocabulary, so no author string can escape
  # into the attribute.
  def code_block_html(value), do: code_block_html(value, [])

  def code_block_html(value, emphasis), do: code_block_html(value, emphasis, nil)

  # `lang` rides as `data-lang` (only when present, so a lang-less block is byte-identical to before):
  # the reader's /assets/bp-paper-code.js paints hljs-* tokens from THE tokenizer the canvas uses
  # (paper-editor/src/code-highlight.js) — view and edit are one producer (Barkdown plan #27).
  #
  # On `:article` the slab's COLOURS ride the `bp-codeblock` class, not the markup
  # (task-2c5d3da1b7f7db25): paper-surface.css paints its ground and ink. Layout
  # and type stay inline. `:email` keeps the inline colours — a mail client has no
  # stylesheet (the code-tabs email leg reuses this emitter).
  def code_block_html(value, emphasis, lang), do: code_block_html(value, emphasis, lang, :article)

  def code_block_html(value, emphasis, lang, :article) do
    ~s|<pre class="bp-codeblock"#{code_lang_attr(lang)} style="border:0;border-radius:var(--bp-codeblock-radius, 0);padding:var(--bp-codeblock-pad, 0.9rem 1.1rem);| <>
      ~s|margin:var(--bp-codeblock-margin, 1.2rem 0);font-family:var(--paper-font-mono, #{@font_mono});font-size:var(--bp-codeblock-size, 0.9rem);line-height:var(--bp-codeblock-lh, 1.5);| <>
      ~s|overflow-x:auto;white-space:pre">#{code_body_html(value, emphasis)}</pre>|
  end

  def code_block_html(value, emphasis, lang, _style) do
    ~s|<pre#{code_lang_attr(lang)} style="background:var(--paper-bg-deep, #eaf1ee);border:0;border-radius:var(--bp-codeblock-radius, 0);color:var(--paper-ink, #15211d);padding:var(--bp-codeblock-pad, 0.9rem 1.1rem);| <>
      ~s|margin:var(--bp-codeblock-margin, 1.2rem 0);font-family:var(--paper-font-mono, #{@font_mono});font-size:var(--bp-codeblock-size, 0.9rem);line-height:var(--bp-codeblock-lh, 1.5);| <>
      ~s|overflow-x:auto;white-space:pre">#{code_body_html(value, emphasis)}</pre>|
  end

  defp code_lang_attr(lang) when is_binary(lang) do
    case String.trim(lang) do
      "" -> ""
      l -> ~s| data-lang="#{escape_attr(l)}"|
    end
  end

  defp code_lang_attr(_), do: ""

  # Split/join on "\n" round-trips the source exactly, including a trailing
  # newline and its final empty segment, so an emphasized block differs from
  # the legacy one ONLY by the spans.
  defp code_body_html(value, []), do: escape_html(value)

  defp code_body_html(value, ranges) do
    if Enum.all?(ranges, fn
         {from, to, _tone} -> is_integer(from) and is_integer(to)
         _other -> false
       end) do
      indexed_code_body_html(value, ranges)
    else
      scanned_code_body_html(value, ranges)
    end
  end

  defp indexed_code_body_html(value, ranges) do
    lines = String.split(value, "\n")
    line_count = length(lines)
    winners = :atomics.new(line_count, signed: false)
    successors = :atomics.new(line_count + 1, signed: false)

    Enum.each(1..(line_count + 1), &:atomics.put(successors, &1, &1))

    ranges
    |> Enum.with_index(1)
    |> Enum.each(fn {{from, to, _tone}, range_index} ->
      first = max(from, 1)
      last = min(to, line_count)

      if first <= last do
        assign_range_winners(winners, successors, first, last, range_index)
      end
    end)

    range_tuple = List.to_tuple(ranges)

    lines
    |> Enum.with_index(1)
    |> Enum.map_join("\n", fn {line, line_number} ->
      case :atomics.get(winners, line_number) do
        0 ->
          escape_html(line)

        range_index ->
          {_from, _to, tone} = elem(range_tuple, range_index - 1)
          emphasized_code_line(line, tone)
      end
    end)
  end

  defp assign_range_winners(winners, successors, first, last, range_index) do
    line = successor(successors, first)

    if line <= last do
      :atomics.put(winners, line, range_index)
      next = successor(successors, line + 1)
      :atomics.put(successors, line, next)
      assign_range_winners(winners, successors, next, last, range_index)
    end
  end

  defp successor(successors, line), do: successor_root(successors, line, [])

  defp successor_root(successors, line, path) do
    case :atomics.get(successors, line) do
      ^line ->
        Enum.each(path, &:atomics.put(successors, &1, line))
        line

      parent ->
        successor_root(successors, parent, [line | path])
    end
  end

  # Preserve the public direct-call behavior for endpoints outside the
  # normalized integer contract. Compose never reaches this path.
  defp scanned_code_body_html(value, ranges) do
    value
    |> String.split("\n")
    |> Enum.with_index(1)
    |> Enum.map_join("\n", fn {line, n} ->
      case Enum.find(ranges, fn {from, to, _tone} -> n >= from and n <= to end) do
        nil ->
          escape_html(line)

        {_from, _to, tone} ->
          emphasized_code_line(line, tone)
      end
    end)
  end

  # `tone` is already narrowed to the closed vocabulary by
  # `Compose.code_emphasis/1`, so no author string can reach here. The public
  # direct-call surface still escapes the value at the interpolation site.
  defp emphasized_code_line(line, tone) do
    ~s|<span class="bp-code-em bp-code-em--#{escape_attr(tone)}">#{escape_html(line)}</span>|
  end

  # The `.bp-section-divider` look: a centered "§" glyph straddling a hairline
  # rule. The glyph sits in an inline-block box with the PAGE colour as its
  # background, masking the rule that runs behind it across the column — so it
  # paints `--paper-bg`, the token the reader body and the Studio surface stand
  # on. It painted `--paper-bg-deep` while the reader body did too; once the
  # page moved to `--paper-bg` a deep mask would read as a tile around the §.
  # (No `hr.section` rule exists in this repo — the only stylesheet restatement
  # of these declarations is the edit mirror
  # `.bp-paper-editor-body .bp-section-divider{,__mark}` in
  # api/assets/paper-editor/src/styles.css; paper-surface.css names the class
  # only in its divider-before-h2 dedup rule.)
  #
  # The `bp-section-divider` class carries NO styling here — every value stays
  # inline, and view_edit_parity_test.exs §8 still compares those inline
  # declarations against the edit mirror. It is a HANDLE: this was the last
  # article block emitting a class-less box, so the reader shell had no way to
  # say anything about a divider's position, and "a divider that sits directly in
  # front of a section head is drawing a boundary the head already draws" is
  # exactly such a claim (paper-surface.css, §divider dedup). The name is the one
  # the edit surface has bound its mirror to since the divider-lockstep slice
  # (`.bp-section-divider` / `.bp-section-divider__mark`), so this closes an
  # asymmetry rather than inventing a second vocabulary for one block.
  #
  # Its COLOURS are not inline (task-2c5d3da1b7f7db25): the rule keeps its width
  # and style here and paper-surface.css paints its colour, the § mark's ground
  # and its ink through these same two classes.
  def section_divider_html do
    ~s|<div class="bp-section-divider" style="position:relative;text-align:center;margin:2.4rem 0;border-top:1px solid">| <>
      ~s|<span class="bp-section-divider__mark" style="position:relative;top:-0.7rem;display:inline-block;padding:0 0.8rem;| <>
      ~s|font-size:1.1rem">§</span></div>|
  end

  # ── diagram / figure HTML emission ─────────────────────────────────────────

  # Entity-encode ONLY the three structural chars Mermaid source can carry
  # (`&` first, then `<` `>`) — NOT quotes/apostrophes. The encoded text lives
  # as the text content of `<pre class="mermaid">`, so it survives the static
  # body_html extractor unchanged AND Mermaid's runtime reads `textContent`
  # (which the browser decodes back to the literal `&`/`<`/`>`). Encoding quotes
  # would be wrong here: Mermaid label syntax uses them and they're harmless as
  # element text.
  def encode_mermaid(source) when is_binary(source) do
    source
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  # Bold "Figure N." run-in: split a "Figure 1. rest" caption so the leading
  # "Figure N." is bolded and the remainder stays plain. Falls back to the whole
  # caption (no bold) when it doesn't match the convention.
  def figcaption_inner(""), do: ""

  def figcaption_inner(caption) do
    case Regex.run(~r/^(Figure\s+\S+?\.)\s*(.*)$/s, caption) do
      [_, lead, rest] ->
        rest_html = if rest == "", do: "", else: " " <> escape_html(rest)
        "<b>#{escape_html(lead)}</b>" <> rest_html

      _ ->
        escape_html(caption)
    end
  end

  # The EVIDENCE BREAKOUT rides these inline styles rather than a stylesheet rule,
  # for the same reason the air beat above it does: a figure has to survive a sink
  # with no paper-surface.css, so the width and the re-centering pull are inline
  # `var(--bp-evidence-*, <fallback>)` reads. Every fallback resolves to "stay in
  # the column" (`100%` / `0px`), so a stylesheet-less sink loses the breakout and
  # nothing else. ARTICLE MODE ONLY — the email/default clauses below keep their
  # flat `margin:16px 0` and no width at all, because an email client has neither
  # a container to measure nor a viewport worth breaking out of.
  #
  # The canonical paper-article figure for a Mermaid diagram. Article mode: a
  # bordered, parchment, inset card whose frame is INLINE below — paper-surface.css
  # carries no `figure` selector, so the card has no stylesheet rule; the figcaption
  # carries the bold "Figure N." run-in and is styled by ONE class,
  # `.bp-figcaption` (paper-surface.css, mirrored on both editor surfaces and
  # gated by view_edit_parity_test.exs §2/§5). Email mode degrades to the
  # caption line + the source as a plain code block (Mermaid never runs there).
  #
  # THE CAPTION IS A CLASS, NOT AN INLINE STYLE (papers/captions-floor). It used
  # to be ~200 bytes of inline `color/font-style/font-size/font-family/max-width`
  # repeated at THREE emit sites, and the third copy (asciicast, below) had
  # drifted to a BARE HEX where its siblings read `var(--paper-ink-soft, …)` —
  # 2.97:1 on the dark ground, a contrast FAIL the token-reading copies did not
  # have (7.05:1). One class cannot drift from itself. The :email/default
  # clauses keep their inline styles: an email client has no stylesheet to carry
  # a class, so their hex fallbacks are load-bearing and stay.
  def diagram_html(source, caption, :article) do
    cap =
      if caption == "" do
        ""
      else
        ~s|<figcaption class="bp-figcaption">#{figcaption_inner(caption)}</figcaption>|
      end

    # The frame's ground and rule colour ride `bp-diagram` (task-2c5d3da1b7f7db25);
    # the border keeps its width and style inline.
    ~s|<figure class="bp-diagram" style="margin:var(--bp-air-figure, 1.6rem) 0 0;margin-inline:var(--bp-evidence-pull, 0px);width:var(--bp-evidence-width, 100%);box-sizing:border-box;padding:1.2rem;border:1px solid;border-radius:4px;overflow-x:auto">| <>
      ~s(<pre class="mermaid">#{encode_mermaid(source)}</pre>) <>
      cap <>
      "</figure>"
  end

  def diagram_html(source, caption, _style) do
    # Email / default: no Mermaid runtime, so show the source as a code block
    # plus the caption. The `<pre class="mermaid">` literal is intentionally
    # ABSENT here — the engine must not be triggered in email contexts.
    cap =
      if caption == "" do
        ""
      else
        ~s(<div style="color:#6b7280;font-style:italic;font-size:0.9em;margin-top:8px">#{figcaption_inner(caption)}</div>)
      end

    ~s(<figure style="margin:16px 0">) <>
      ~s(<pre style="background:#f3f4f6;padding:12px;font-family:#{@font_mono};font-size:0.9em;overflow:auto;white-space:pre-wrap">#{escape_html(source)}</pre>) <>
      cap <>
      "</figure>"
  end

  # The asciinema terminal-recording figure. Article mode: a bordered mount
  # point the PaperMermaid hook's `runAsciicast()` upgrades into a live player
  # at runtime. The cast URL is carried in `data-cast-src` via `safe_url` (scheme
  # allowlist + attribute escape). The figcaption reuses diagram_html's article
  # class, `.bp-figcaption` — this is the site that had drifted to a hard-coded
  # ink hex (2.97:1 on dark) while its two siblings read the soft-ink token.
  # Email / default mode: no player runtime — degrade to a plain link.
  #
  # `poster` is the block's OPTIONAL resting frame — the asciinema-player
  # `poster` option, an npt timestamp (`"npt:1:23"`) or `"end"`. A recording
  # that opens on a banner and a reading pause posters as near-empty black at
  # the hardcoded `npt:0:1` default, so a block may name a later, FULL frame.
  # It rides `data-cast-poster` and is emitted ONLY when set — an unset poster
  # leaves the mount byte-identical to before, so every existing paper (and the
  # pd-golden/pd-parity fixtures) is untouched and the two client twins keep
  # owning the `npt:0:1` fallback. The value is attribute-escaped and handed to
  # the player verbatim (asciinema ignores a poster it cannot parse); it is NOT
  # a URL, so `safe_url` (the `src`/video-poster helper) does not apply.
  def asciicast_html(src, caption, poster, style),
    do: asciicast_html(src, caption, poster, nil, style)

  def asciicast_html(src, caption, poster, rows, :article) do
    cap =
      if caption == "" do
        ""
      else
        ~s|<figcaption class="bp-figcaption">#{figcaption_inner(caption)}</figcaption>|
      end

    poster_attr =
      if poster == "", do: "", else: ~s( data-cast-poster="#{escape_html(poster)}")

    rows_attr =
      if is_integer(rows) and rows in 6..40, do: ~s( data-cast-rows="#{rows}"), else: ""

    # `~s|…|`, not `~s(…)`: a paren-delimited sigil whose body contains
    # `var(--paper-rule, #e2e6e5)` makes the tokenizer read `border-radius:6px`
    # as a keyword argument ("keyword argument must be followed by space after:
    # radius:") and the file will not compile. The pipe delimiter has no such
    # ambiguity, and the sibling figure/divider strings above already use it.
    ~s|<figure style="margin:var(--bp-air-asciicast, 1.6rem) 0 0;margin-inline:var(--bp-evidence-pull, 0px);width:var(--bp-evidence-width, 100%);box-sizing:border-box;overflow-x:auto">| <>
      ~s|<div class="bp-asciicast" data-cast-src="#{safe_url(src)}"#{poster_attr}#{rows_attr} style="border:1px solid;border-radius:6px;overflow:hidden"></div>| <>
      cap <>
      "</figure>"
  end

  def asciicast_html(src, caption, _poster, _rows, _style) do
    # Email / default: no asciinema runtime, so link to the recording instead of
    # mounting a player. The `bp-asciicast` mount point is intentionally ABSENT
    # here — the hook must not be triggered in email contexts.
    cap =
      if caption == "" do
        ""
      else
        ~s(<div style="color:#6b7280;font-style:italic;font-size:0.9em;margin-top:8px">#{figcaption_inner(caption)}</div>)
      end

    ~s(<figure style="margin:16px 0">) <>
      ~s(<a href="#{safe_url(src)}">#{escape_html(Chrome.t("Terminal recording"))}</a>) <>
      cap <>
      "</figure>"
  end

  # Plain `<video>` file block (B062) — a native browser element, zero client
  # JS. Article mode emits the real `<video controls>` (plus optional
  # `poster`/`loop` attrs and a `<track>` per caption); email/default has no
  # video runtime, so it degrades to the poster image (if any) linking to the
  # src, else a plain "Watch the video" link (the asciicast degrade
  # precedent). `captions` is a pre-filtered list of `%{"lang" => …, "src" =>
  # …}` maps — the compose_block caller owns that filtering.
  #
  # `preload="none"` is explicit (#22965): with no `preload` the browser picks
  # `metadata`, so a long Paper fetched every video before the reader scrolled.
  # `none` fetches nothing until play; the poster (when set) still shows. The
  # block schema has no `preload` key, so this is fixed, not authored.
  def video_html(src, poster, captions, loop, :article) do
    poster_attr = if poster == "", do: "", else: ~s( poster="#{safe_url(poster)}")
    loop_attr = if loop, do: " loop", else: ""

    tracks =
      Enum.map_join(captions, "", fn c ->
        lang = Map.get(c, "lang", "")
        track_src = Map.get(c, "src", "")
        lang_attr = if lang == "", do: "", else: ~s( srclang="#{escape_html(lang)}")
        ~s(<track kind="captions"#{lang_attr} src="#{safe_url(track_src)}">)
      end)

    ~s|<figure style="margin:var(--bp-air-figure, 1.6rem) 0 0;margin-inline:var(--bp-evidence-pull, 0px);width:var(--bp-evidence-width, 100%);box-sizing:border-box;overflow-x:auto">| <>
      ~s(<video controls playsinline preload="none" style="max-width:100%;border-radius:6px"#{poster_attr}#{loop_attr} src="#{safe_url(src)}">) <>
      tracks <>
      "</video></figure>"
  end

  def video_html(src, poster, _captions, _loop, _style) do
    poster_img =
      if poster == "" do
        ""
      else
        ~s(<img src="#{safe_url(poster)}" alt="" style="max-width:100%;border-radius:6px;display:block;margin-bottom:8px">)
      end

    ~s(<figure style="margin:16px 0">) <>
      poster_img <>
      ~s(<a href="#{safe_url(src)}">#{escape_html(Chrome.t("Watch the video"))}</a>) <>
      "</figure>"
  end
end

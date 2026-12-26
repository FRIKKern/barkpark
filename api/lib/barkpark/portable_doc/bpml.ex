defmodule Barkpark.PortableDoc.Bpml do
  @moduledoc """
  BPML — the Barkpark Markup Language. A readable, strict markup that is an
  isomorphic VIEW of a PortableDoc block tree (masterplan
  `2026-08-13-portabledoc-source-masterplan`, W1). A STANDALONE parser+printer
  pair beside `Barkpark.PortableDoc.FromMarkdown` — pure, no Repo, no I/O.

  ## The law

    * **Isomorphism.** `parse_blocks(print_blocks(blocks)) == blocks` for every
      block tree in the kernel vocabulary — id-stable, key-stable, byte-equal.
      BPML carries no logic (no variables, loops, includes), so nothing can be
      lost in either direction. The property test in `bpml_test.exs` is the
      gate; a construct that cannot round-trip does not enter the grammar.
    * **Naming.** When HTML has a name for it, BPML uses HTML's name
      (`<h1> <p> <ul> <b> <a>`); new tags name what the reader shows
      (`<stats> <callout> <section>`). `<strong>`/`<em>` parse as aliases and
      print canonically as `<b>`/`<i>`.
    * **Strictness.** Unknown tags, unknown attributes, and text outside a
      text-bearing element are ERRORS, each carrying the fix (`hint`) — the
      publish wall's errors-that-teach pattern applied to syntax. Parsing
      collects every error it can reach (validate-all spirit), not just the
      first.

  ## Canonical form

  The printer emits ONE canonical spelling: two-space indentation, inline
  content on one line inside its tag, attributes in a fixed order (`id` first),
  `&amp; &lt; &gt;` escaped in text and additionally `&quot;` in attributes.
  Adjacent UNMARKED text nodes merge on round-trip (they are indistinguishable
  in markup) — the one documented canonicalization.

  ## Kernel vocabulary

  Block tags: `paper section (layout) p pullquote ingress eyebrow h1 h2 h3 h4 h5 h6 byline/item
  ul/li table/tr/th/td code diagram route stats/stat notes/note note steps/step
  callout figure asciicast columns/column`.
  Inline tags: `b i code u s mark sub sup a` (→ marks `strong em code underline strike highlight sub sup`,
  and `<a href>` → a `link` node).
  """

  alias Barkpark.PortableDoc.Bpml.{CalloutBody, Parser, Printer}

  @type blocks :: [map()]
  @type errors :: [
          %{code: String.t(), message: String.t(), line: pos_integer(), hint: String.t()}
        ]

  @doc "Blocks → canonical BPML (no `<paper>` wrapper)."
  @spec print_blocks(blocks) :: String.t()
  defdelegate print_blocks(blocks), to: Printer

  @doc "Whole paper map (`slug`/`title`/optional `description`+`tags`/`blocks`) → canonical BPML document."
  @spec print_paper(map()) :: String.t()
  defdelegate print_paper(paper), to: Printer

  @doc "BPML fragment → `{:ok, blocks}` | `{:error, errors}` (all reachable errors, teaching hints included)."
  @spec parse_blocks(String.t()) :: {:ok, blocks} | {:error, errors}
  def parse_blocks(bpml) do
    with {:ok, blocks} <- Parser.parse_blocks(bpml), do: CalloutBody.clean(blocks)
  end

  @doc """
  BPML `<paper>` document → `{:ok, paper_map}` | `{:error, errors}`. A `<kept>`
  line is an error here; only a push reads it (`parse_copy/1`).
  """
  @spec parse_paper(String.t()) :: {:ok, map()} | {:error, errors}
  def parse_paper(bpml) do
    with {:ok, paper} <- Parser.parse_paper(bpml),
         {:ok, blocks} <- CalloutBody.clean(paper["blocks"] || []) do
      {:ok, paper |> Map.delete("print") |> Map.put("blocks", blocks)}
    end
  end

  @doc """
  A pulled working copy as a push reads it: `<paper print>` kept, inline
  callouts marked and `<kept>` lines read as `"$kept"` blocks, for
  `CalloutBody.resolve/4`. Nothing else may store what this returns.
  """
  @spec parse_copy(String.t()) :: {:ok, map()} | {:error, errors}
  defdelegate parse_copy(bpml), to: Parser, as: :parse_paper

  @doc "`parse_copy/1` for a fragment with no `<paper>`."
  @spec parse_copy_blocks(String.t()) :: {:ok, blocks} | {:error, errors}
  defdelegate parse_copy_blocks(bpml), to: Parser, as: :parse_blocks

  @doc "A `parse_copy/1` paper as any other caller reads it (`parse_paper/1`)."
  @spec clean_copy(map()) :: {:ok, map()} | {:error, errors}
  def clean_copy(%{} = paper) do
    with {:ok, blocks} <- CalloutBody.clean(paper["blocks"] || []) do
      {:ok, paper |> Map.delete("print") |> Map.put("blocks", blocks)}
    end
  end

  @doc """
  The machine-readable BPML contract for `/v1/capabilities` (masterplan W0):
  block tags with their allowed attributes, the inline alias→mark table, and a
  DERIVED digest — sha256 over an explicitly sorted rendering, so it is stable
  across nodes and moves exactly when the grammar moves (the same
  derive-don't-hand-bump doctrine as the renderer's source digest). Clients
  echo the digest to detect that their generated types have gone stale.

  ### Deliberate grammar moves (the digest moved here on purpose)

    * A callout's body (task-4c27c15194ae9369): `<callout>` gains the
      structured form `<content>` + `<slot name="body">`, `<paper>` gains
      `print`, and `<kept>` is the pull's line for a block holding a callout
      BPML cannot write. `content` now appears in this contract.

    * `<stat verdict>` (task-8bdef19b5acef8a8) — the stat VERDICT shipped in the
      render leg (`render/data_viz.ex` `stat_html/1` paints `.bp-stat__v--loss` /
      `--peace`) and its JS mirror, but NOT in BPML: `<stat>` spelled
      `label value denom` only, so an authored verdict was dropped the moment a
      document round-tripped through BPML, silently repainting the digits back to
      `--paper-ink`. `verdict` now rides LAST in the `<stat>` attribute row — a
      widening, so every pre-existing verdict-free stat prints byte-identically
      and only clients that want the new key need regenerate. This IS the
      deliberate decision the printer's comment asked someone to make; it is not
      a silent widening.
    * `<stat dots>` (pe-bl-stat-tile-dots) — the stat's trial dots
      (`%{"on" => 2, "of" => 10}`, drawn by `render/data_viz.ex` `dots_html/1`
      and its JS and TUI mirrors) ride LAST in the `<stat>` row as `dots="2/10"`,
      so an unedited round-trip keeps them. A widening: a dot-less stat prints
      byte-identically.
    * The Run-4 round-trip matrix (`test/barkpark/round_trip_integrity_matrix_test.exs`)
      found an UNEDITED pull → push of the golden corpus rewriting stored data:
      a `lineage` node's `unit`/`value`, a `stat`'s `source`, the
      `sourceDefault` of `stats`/`stat-grid`/`lineage` and an `expandable`'s
      `open` were not spelled, so they were dropped. Each now rides LAST in its
      element's row — again a widening: a block without those keys prints
      byte-identically.
    * A section's `<layout>` (`Bpml.SectionLayout`): the first child of a
      `<section>`, with `<grid>`, `<frame>`, `<pin>`, `<places>`, `<place>`,
      `<relations>` and `<relation>` inside it. Before it, a pull left the
      layout out and the write wall refused every edit inside a laid-out
      section (`bpml_unshown` at `layout`). A section without a layout prints
      byte-identically.
    * `<br/>`: the writer's own line break, the mark `br` on a "\\n"
      (`Spec.Marks`). Before it, a pull kept such a block out of the text. A
      "\\n" without the mark prints byte-identically.
  """
  @spec vocabulary() :: map()
  def vocabulary do
    blocks =
      Parser.block_attrs()
      |> Map.take(
        Parser.known_block_tags() ++
          [
            "paper",
            "stat",
            # the grid/widget tier's child elements (criterion 1) — a client
            # generating types from this contract needs the CHILD attribute
            # rows too, not just the block tags that hold them.
            "ref",
            "card",
            "node",
            "entry",
            "bar",
            "lineage-node",
            "series",
            "step",
            # the flagship taste tier's positional child (task-2957c0caa1ffd1b0)
            # — a `<column>` missing here silently drops from /v1/capabilities
            # and a client generating types cannot spell a `columns` block.
            "column",
            # a callout's own text in its structured form (task-4c27c15194ae9369);
            # `slot` and `kept` are block tags, listed above.
            "content",
            # a section's layout and its parts (Bpml.SectionLayout)
            "layout",
            "grid",
            "frame",
            "pin",
            "places",
            "place",
            "relations",
            "relation",
            "item",
            "li",
            "tr",
            "th",
            "td",
            "meta",
            "description",
            "tag",
            "a",
            "br"
          ]
      )

    vocab = %{
      "blocks" => blocks,
      "inline" => Parser.inline_marks(),
      "formats" => ["json", "bpml"]
    }

    digest =
      :crypto.hash(:sha256, :erlang.iolist_to_binary(canonical(vocab)))
      |> Base.encode16(case: :lower)

    Map.put(vocab, "digest", "bpml-" <> binary_part(digest, 0, 16))
  end

  # Deterministic rendering for the digest: maps sort by key; lists keep their
  # order (attribute order is part of the contract).
  defp canonical(map) when is_map(map),
    do: [
      "{",
      map |> Enum.sort() |> Enum.map(fn {k, v} -> [to_string(k), ":", canonical(v), ","] end),
      "}"
    ]

  defp canonical(list) when is_list(list), do: ["[", Enum.map(list, &[canonical(&1), ","]), "]"]
  defp canonical(other), do: to_string(other)
end

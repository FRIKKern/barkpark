defmodule Barkpark.Search.Decompounds do
  @moduledoc """
  Compound-word rules for one search surface (#23006).

  Norwegian writes compounds as one word: `barnebok`, `krimroman`. A stemmer
  leaves them whole, so a search for `bok` never finds `barnebok`. A decompound
  rule names the parts of one compound:

      barnebok = barne + bok

  It is stored as a `search_synonyms` row with `kind: "decompound"`,
  `from_query` the compound and `to_query` the parts joined by one space
  (`"barne bok"`). Rows share the synonym table's surface, scope and workspace
  keys, its tenant read boundary and its list/delete endpoints.

  Rules act only on a surface whose config has `decompound` on
  (`SurfaceConfigs`): then a query word that is a part of a rule also matches
  the compound. The rule does nothing to plain synonym expansion or to
  `corrected_to` (`Synonyms` leaves `decompound` rows out of both).
  """

  import Ecto.Query
  alias Barkpark.Content.Scope
  alias Barkpark.Repo
  alias Barkpark.Search.{Sanitizer, Synonym}

  @kind "decompound"

  @doc "The `kind` a decompound rule row carries."
  def kind, do: @kind

  @doc """
  Normalize a rule: the compound and its parts, lowercased and trimmed.

  `parts` is a list, or one string split on `+`, `,` or whitespace
  (`"barne+bok"`, `"barne bok"`). A list must hold only strings. A rule needs one compound word and at least
  two part words, none of them the compound itself.
  """
  @spec normalize(term(), term()) :: {:ok, String.t(), [String.t()]} | {:error, String.t()}
  def normalize(compound, parts) when is_list(parts) and parts != [] do
    if Enum.all?(parts, &is_binary/1),
      do: normalize_parts(compound, parts),
      else: {:error, "each part must be a string"}
  end

  def normalize(compound, parts), do: normalize_parts(compound, parts)

  defp normalize_parts(compound, parts) do
    compound = if is_binary(compound), do: Sanitizer.normalize(compound), else: ""
    parts = parts |> split_parts() |> Enum.map(&Sanitizer.normalize/1) |> Enum.reject(&(&1 == ""))

    cond do
      compound == "" -> {:error, "compound is required"}
      String.contains?(compound, " ") -> {:error, "compound must be one word"}
      length(parts) < 2 -> {:error, "a compound needs at least two parts"}
      Enum.any?(parts, &String.contains?(&1, " ")) -> {:error, "each part must be one word"}
      compound in parts -> {:error, "a part cannot be the compound itself"}
      true -> {:ok, compound, parts}
    end
  end

  defp split_parts(parts) when is_list(parts),
    do: Enum.flat_map(parts, &String.split(&1, ~r/[+,\s]+/u, trim: true))

  defp split_parts(parts) when is_binary(parts), do: String.split(parts, ~r/[+,\s]+/u, trim: true)
  defp split_parts(_), do: []

  @doc """
  For each query word, the compounds that hold it as a part, in one read.

  Only enabled rules of this surface, scope and workspace (plus the shared
  NULL-workspace layer, as for synonyms) count. A word that is no part of any
  rule maps to `[]`.
  """
  @spec compounds_for(String.t(), String.t(), [String.t()], binary() | nil) ::
          %{String.t() => [String.t()]}
  def compounds_for(surface, scope, words, workspace_id)
      when is_binary(surface) and is_binary(scope) and is_list(words) do
    keyed = for w <- words, is_binary(w), do: {w, Sanitizer.normalize(w)}
    normals = keyed |> Enum.map(&elem(&1, 1)) |> Enum.reject(&(&1 == "")) |> Enum.uniq()

    rules =
      if normals == [] do
        []
      else
        from(s in Synonym,
          where:
            s.surface == ^surface and s.scope == ^scope and s.enabled == true and
              s.kind == @kind and
              fragment("string_to_array(?, ' ') && ?::text[]", s.to_query, ^normals),
          order_by: [asc: s.from_query],
          select: {s.from_query, s.to_query}
        )
        # global-read: rules share the synonym table's deliberate NULL-workspace layer (see Synonyms.scope_to_workspace/2); nil maps to :shared_only, so an unresolved tenant reads that layer alone, never another workspace's rules.
        |> Scope.scope_to_workspace_including_global(workspace_id || :shared_only, nil)
        |> Repo.all()
      end

    Map.new(keyed, fn {word, n} ->
      {word,
       for({compound, parts} <- rules, n in String.split(parts, " "), uniq: true, do: compound)}
    end)
  end
end

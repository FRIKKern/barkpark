defmodule Barkpark.Content.PortableTextStrings do
  @moduledoc """
  Refuses a plain string in a Portable Text `richText` field on the client
  write doors (owner, 2026-12-06, task-d15c95c3588a7105).

  A Portable Text field stores an array of blocks (ruling #44). `/v1` used to
  store a string sent there (most often HTML) as it came, on `create`,
  `createOrReplace` and a `patch` `set`, and a `set` replaced stored blocks
  with it. Now such a write is a 422 `validation_failed` whose `details`
  names each field.

  WHICH FIELDS. The ones `Barkpark.Content.ShapeMigrations.HtmlRichText`
  counts and converts (`HtmlRichText.kind/1`): top-level `richText` fields
  whose format is Portable Text (`Barkpark.Content.RichTextFormat`). Not the
  legacy `body` / `blocks` region, not PortableDoc fields, not plugin-owned
  types (`Barkpark.Content.CanonicalShapes`). So the census of stored HTML
  strings is a count of exactly the documents this rule touches.

  WHAT IS REFUSED. A non-blank string the write sets: one that differs from
  the field's value on the row the write starts from. A document that already
  holds an HTML string (stored before this rule) keeps taking writes to its
  other fields, and a re-send of the whole document with the same string
  passes. A blank string is left alone, as the census leaves it. A bound
  block in `blocks` (`fieldName` + `value`) counts as a write to its field.

  WHO. A client write: `source: :api` with a caller context, admin or not
  (both HTTP doors set one, `BarkparkWeb.ScopeHelpers.scope_opts/1`).
  Replication (`source: :sync`) and server code with no caller context are
  not checked. Studio writes through `Barkpark.Content.Writer`, not these
  doors.
  """

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Content.CanonicalShapes
  alias Barkpark.Content.Document
  alias Barkpark.Content.ShapeMigrations.HtmlRichText
  alias Barkpark.PortableDoc.Projection

  @message "is a Portable Text field: send an array of blocks, not a string"
  @hint ~s(Send the field as Portable Text blocks, e.g. [{"_type":"block","children":[{"_type":"span","text":"…"}]}], or leave it out.)

  @doc """
  `:ok`, or `{:error, {:validation_failed, "document", details, hint}}` naming
  each Portable Text field `merged` sets to a string. `base` is as in
  `Barkpark.Content.ReadOnlyFields.check/5`: a row, a content map, or a
  zero-arity function returning one, read only when a field is in question.
  """
  @spec check(String.t() | nil, term(), map(), String.t(), keyword()) :: :ok | {:error, term()}
  def check(type, base, merged, dataset, opts) do
    with true <- client_write?(opts) and is_binary(type) and not CanonicalShapes.exempt?(type),
         merged = as_stored(merged),
         [_ | _] = strings <- strings(merged),
         [_ | _] = fields <- portable_text_fields(type, dataset, opts),
         [_ | _] = names <- Enum.filter(strings, &(&1 in fields)),
         base = content_of(if is_function(base, 0), do: base.(), else: base),
         [_ | _] = changed <- Enum.filter(names, &(Map.get(base, &1) != Map.get(merged, &1))) do
      details = Map.new(changed, &{&1, [@message]})
      {:error, {:validation_failed, "document", details, @hint}}
    else
      _ -> :ok
    end
  end

  defp client_write?(opts) do
    Keyword.get(opts, :source, :api) == :api and
      match?(%CallerContext{}, Keyword.get(opts, :caller_context))
  end

  # `merged` as the writer will store it: a bound block in `blocks` (one
  # with a `fieldName`) is copied into `content[fieldName]`, the last one
  # for a name winning (`PortableDoc.Projection.project/3`). So a string
  # sent as a bound block's value is judged as one sent in the field.
  defp as_stored(%{"blocks" => [_ | _] = blocks} = merged) do
    projected =
      for b <- blocks,
          is_map(b) and Projection.bound?(b),
          into: %{},
          do: {b["fieldName"], Projection.projected_value(b)}

    Map.merge(merged, projected)
  end

  defp as_stored(merged), do: merged

  # The keys `merged` holds a non-blank string under.
  defp strings(merged) when is_map(merged) do
    for {key, value} <- merged,
        is_binary(key) and is_binary(value) and String.trim(value) != "",
        do: key
  end

  defp strings(_merged), do: []

  defp portable_text_fields(type, dataset, opts) do
    case Content.resolve_schema(type, dataset, opts) do
      {:ok, %{fields: fields}} when is_list(fields) ->
        for f when is_map(f) <- fields, HtmlRichText.kind(f) == :html, do: f["name"] || f[:name]

      _ ->
        []
    end
  end

  defp content_of(%Document{content: content}) when is_map(content), do: content
  defp content_of(%{content: content}) when is_map(content), do: content
  defp content_of(%{} = content), do: content
  defp content_of(_), do: %{}
end

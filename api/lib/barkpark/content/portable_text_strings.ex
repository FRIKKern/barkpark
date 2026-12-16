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
  counts and converts (`HtmlRichText.kind/1`): `richText` fields whose
  format is Portable Text (`Barkpark.Content.RichTextFormat`), at the top or
  inside a `composite`, an `image` or `file`'s `fields`, or an `arrayOf`
  (`Barkpark.Content.PortableTextPaths`, task-9dabc249e8881015). Not the legacy `body` / `blocks` region, not
  PortableDoc fields, not plugin-owned types
  (`Barkpark.Content.CanonicalShapes`). So the census of stored HTML strings
  is a count of exactly the documents this rule touches. `details` names a
  nested field by its patch path: `meta.inner`, `items[_key=="k1"].inner`.

  WHAT IS REFUSED. A non-blank string the write sets: one the row the write
  starts from does not hold at the same path. A document that already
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
  alias Barkpark.Content.PortableTextPaths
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
         [_ | _] = fields <- portable_text_fields(type, dataset, opts),
         [_ | _] = strings <- PortableTextPaths.strings(fields, merged),
         base = content_of(if is_function(base, 0), do: base.(), else: base),
         stored = MapSet.new(PortableTextPaths.strings(fields, base)),
         [_ | _] = changed <- Enum.reject(strings, &MapSet.member?(stored, &1)) do
      details = Map.new(changed, fn {path, _string} -> {path, [@message]} end)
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

  # The top-level fields a Portable Text field sits in, at any depth: the
  # ones the census counts (`HtmlRichText.kind/1`).
  defp portable_text_fields(type, dataset, opts) do
    case Content.resolve_schema(type, dataset, opts) do
      {:ok, %{fields: fields}} when is_list(fields) ->
        Enum.filter(fields, &(is_map(&1) and HtmlRichText.kind(&1) != nil))

      _ ->
        []
    end
  end

  defp content_of(%Document{content: content}) when is_map(content), do: content
  defp content_of(%{content: content}) when is_map(content), do: content
  defp content_of(%{} = content), do: content
  defp content_of(_), do: %{}
end

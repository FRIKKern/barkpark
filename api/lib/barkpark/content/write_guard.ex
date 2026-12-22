defmodule Barkpark.Content.WriteGuard do
  @moduledoc """
  `ifRevisionID` and `ifMatch` beside the fields of a whole-document write
  (`create`, `createOrReplace`, `createIfNotExists`, `replace`) say which
  revision the caller read. They are about the write and are never part of the
  document (task-6d627ae2752ff188): older servers stored them as fields, and
  the document sent back as read was then refused by its own old revision.

    * `rev/4` is the revision a write is guarded by.
    * `drop/4` keeps the names out of what is stored. A document that holds one
      from before loses it at its next whole write or patch.
    * `hide/3` keeps such a leftover out of what is read, so that it does not
      come back as a guard. Documents nobody writes are not changed.

  A type that declares a field with one of these names owns the name, as a type
  that declares `status` does: beside the document's fields it is the field's
  value, stored and read as any other, and does not guard. Such a write is
  guarded by the other name, by the `If-Match` header, or by either name beside
  a `content` map.

  A document copied from elsewhere (`restore: true`, server sync) is data, so a
  leftover in it does not guard either. An `If-Match` header still does.
  """

  alias Barkpark.Content
  alias Barkpark.Content.{SchemaDefinition, Writer}

  @names ~w(ifRevisionID ifMatch)

  @doc "The guard names the type declares as fields of its own."
  @spec declared(term(), term(), keyword()) :: [String.t()]
  def declared(type, dataset, opts) when is_binary(type) and is_binary(dataset) do
    case Content.resolve_schema(type, dataset, opts) do
      {:ok, schema} -> declared_by(schema)
      :error -> []
    end
  end

  def declared(_type, _dataset, _opts), do: []

  @doc """
  The revision a whole-document write is guarded by, or nil. `opts[:if_match]`
  is the request's `If-Match` header; a guard in the body wins over it.
  """
  @spec rev(term(), term(), term(), keyword()) :: term()
  def rev(attrs, type, dataset, opts) do
    body = if sent?(attrs), do: Map.drop(attrs, data_names(attrs, type, dataset, opts)), else: %{}
    body["ifRevisionID"] || body["ifMatch"] || opts[:if_match]
  end

  # The names that are document data in this body, not guards.
  defp data_names(attrs, type, dataset, opts) do
    cond do
      opts[:source] == :sync -> @names
      Writer.envelope_shape(type, attrs, dataset, opts) == :nested -> []
      opts[:restore] == true -> @names
      true -> declared(type, dataset, opts)
    end
  end

  @doc "Write attributes whose `content` holds no guard name the type does not declare."
  @spec drop(map(), term(), term(), keyword()) :: map()
  def drop(%{"content" => content} = attrs, type, dataset, opts) do
    if sent?(content),
      do: %{attrs | "content" => Map.drop(content, @names -- declared(type, dataset, opts))},
      else: attrs
  end

  def drop(attrs, _type, _dataset, _opts), do: attrs

  @doc """
  Stored fields as a reader sees them. The server's own render without a schema
  (`:internal`) cannot tell a leftover from a declared field and keeps both.
  """
  @spec hide(map(), term(), term()) :: map()
  def hide(content, nil, :internal), do: content

  def hide(content, schema, _caller) do
    if sent?(content), do: Map.drop(content, @names -- declared_by(schema)), else: content
  end

  @doc """
  A document to push to another server, guarded by `rev`: `{:ok, body}`, or
  `:error` when the type declares both names and no name is left for a guard.
  """
  @spec put(map(), String.t(), [String.t()]) :: {:ok, map()} | :error
  def put(doc, rev, declared) do
    case @names -- declared do
      [name | _] -> {:ok, doc |> strip(declared) |> Map.put(name, rev)}
      [] -> :error
    end
  end

  @doc "`doc` without the guard names that are not in `declared`."
  @spec strip(map(), [String.t()]) :: map()
  def strip(doc, declared), do: Map.drop(doc, @names -- declared)

  defp declared_by(schema), do: Enum.filter(@names, &SchemaDefinition.declares_field?(schema, &1))

  defp sent?(%{} = map), do: Enum.any?(@names, &is_map_key(map, &1))
  defp sent?(_), do: false
end

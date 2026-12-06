defmodule Barkpark.Plugins.Barkifact.Guard do
  @moduledoc """
  Only the Barkifact plugin writes, deletes or unpublishes a `barkifact`
  document.

  A page's owner, its `ifRev` check, its file manifest and its blobs are kept
  consistent by the plugin's own routes. Every other door to the same row
  would skip them: the raw mutate door (`/v1/data/mutate`, `bp doc`, MCP
  `--tools all`), the generic writer behind Studio's desk, and a generic
  delete or unpublish. Delete is a one-way door that needs a person in the
  Studio pane. So this module refuses all of them for type `barkifact`, at
  three seams core already offers:

    * `refuse_raw_mutation/6` — a mutate-door fence, in both phases
      (`:before_rev` runs on the create family, `:after_claim` on
      `createOrReplace`, `replace` and `patch`);
    * `refuse_foreign_write/6` — a pre-write fence on the core writer;
    * `before_delete/1` and `before_unpublish/1` — lifecycle hooks that halt.

  The plugin's own writes run inside `as_plugin/1`, which sets a flag in the
  calling process. The flag is process-local and never reachable from a
  request body, so no caller can claim it.
  """

  @type_name "barkifact"
  @flag {__MODULE__, :plugin_write}

  @doc """
  Run `fun` as the plugin: writes, deletes and unpublishes of type
  `barkifact` made inside it pass the guard. The flag is cleared afterwards,
  even when `fun` raises.
  """
  @spec as_plugin((-> result)) :: result when result: term()
  def as_plugin(fun) when is_function(fun, 0) do
    prior = Process.get(@flag)
    Process.put(@flag, true)

    try do
      fun.()
    after
      if prior, do: Process.put(@flag, prior), else: Process.delete(@flag)
    end
  end

  @doc "True inside `as_plugin/1`."
  @spec plugin?() :: boolean()
  def plugin?, do: Process.get(@flag) == true

  @doc "Mutate-door fence: no raw mutation of a `barkifact` row."
  def refuse_raw_mutation(@type_name, _existing, _merged, _op, _dataset, opts), do: refuse(opts)
  def refuse_raw_mutation(_type, _existing, _merged, _op, _dataset, _opts), do: :ok

  @doc "Pre-write fence: the core writer refuses a `barkifact` write the plugin did not start."
  def refuse_foreign_write(@type_name, _attrs, _dataset, _doc_id, _prev_doc, opts),
    do: refuse(opts)

  def refuse_foreign_write(_type, _attrs, _dataset, _doc_id, _prev_doc, _opts), do: :ok

  @doc "Lifecycle hook: a `barkifact` is deleted only by the plugin (the Studio confirm)."
  # A system teardown (`source: :worker`: deleting a workspace or a dataset)
  # removes pages with everything else; only a user door is refused.
  def before_delete(%{ctx: %{source: :worker}}), do: :ok
  def before_delete(%{doc: doc}), do: halt_unless_plugin(doc, "delete")
  def before_delete(_payload), do: :ok

  @doc "Lifecycle hook: a `barkifact` is never unpublished through the generic door."
  def before_unpublish(%{doc: doc}), do: halt_unless_plugin(doc, "unpublish")
  def before_unpublish(_payload), do: :ok

  @doc """
  Pre-publish fence (`:in_transaction`, run after core locks the published
  row `FOR UPDATE`): a Barkifact publish carries the rev its caller read
  (`opts[:barkifact_if_rev]`), and it must still be the locked row's rev. Two
  publishes over the same rev can't both land: the second sees the first's
  rev here and rolls back with `rev_mismatch`.
  """
  def same_rev_in_transaction(@type_name, %{rev: locked_rev}, _pub_attrs, opts) do
    case Keyword.get(opts, :barkifact_if_rev) do
      nil ->
        :ok

      ^locked_rev ->
        :ok

      _other ->
        {:error,
         {:rev_mismatch, %{expected: Keyword.get(opts, :barkifact_if_rev), actual: locked_rev}}}
    end
  end

  def same_rev_in_transaction(_type, _locked, _pub_attrs, _opts), do: :ok

  # The plugin itself, a system job (`source: :worker`) and a bundle restore
  # (`restore: true`, which replays rows the plugin wrote) pass; a user door
  # (the raw mutate API, Studio's desk, `bp doc`) is refused.
  defp refuse(opts) do
    cond do
      plugin?() -> :ok
      Keyword.get(opts, :source) == :worker -> :ok
      Keyword.get(opts, :restore) == true -> :ok
      true -> {:error, :forbidden}
    end
  end

  defp halt_unless_plugin(doc, verb) do
    cond do
      doc_type(doc) != @type_name ->
        :ok

      plugin?() ->
        :ok

      true ->
        {:halt,
         "A Barkifact page can't be #{verb}d here. Open it in Studio's Barkifacts pane: " <>
           "deleting a page needs a person to confirm it."}
    end
  end

  defp doc_type(%{type: type}), do: type
  defp doc_type(%{"type" => type}), do: type
  defp doc_type(%{"_type" => type}), do: type
  defp doc_type(_), do: nil
end

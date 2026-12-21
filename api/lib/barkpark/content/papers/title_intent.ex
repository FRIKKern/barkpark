defmodule Barkpark.Content.Papers.TitleIntent do
  @moduledoc """
  Remember what the author sent before a flat envelope supplies nil, a patch
  copies the current column, or list_preview derives a name. Only a new
  author title may become a content title. Readers trust that field even
  after the source of a derived column has been redacted.
  """

  alias Barkpark.Content.Papers.{ReaderTitle, Template}
  alias Barkpark.PortableDoc.Projection

  def capture(opts, "paper", attrs) do
    Keyword.put_new_lazy(opts, :paper_title_intent, fn ->
      cond do
        opts[:restore] == true or opts[:restore_revision] == true -> :restore
        opts[:exclusive] == :clone -> :derived
        true -> intent(Map.fetch(attrs, "title"))
      end
    end)
  end

  def capture(opts, _, _), do: opts

  defp intent(:error), do: :omitted
  defp intent({:ok, nil}), do: :clear

  defp intent({:ok, value}) when is_binary(value) do
    if String.trim(value) == "", do: :clear, else: {:set, value}
  end

  defp intent(_), do: :derived

  # Patches are merged before Writer sees them. In particular an explicit
  # null and a missing key would both take the old column via ||.
  def patch(opts, "paper", patch) do
    set = patch["set"] || %{}
    unset = patch["unset"]

    if is_list(unset) and "title" in unset and not Map.has_key?(set, "title"),
      do: Keyword.put(opts, :paper_title_intent, :clear),
      else: capture(opts, "paper", set)
  end

  def patch(opts, _, _), do: opts

  # Moving an otherwise unsupported column into the readable content title
  # confirms it. Require the caller's revision for this replacement. The
  # mutation and writer already compare a supplied revision at read and write.
  def check_confirmation(
        %{type: "paper", title: title} = draft,
        %{"title" => title},
        expected
      )
      when is_binary(title) and title != "" and expected in [nil, ""] do
    if ReaderTitle.bindings?(draft.content) or ReaderTitle.saved_title?(draft) do
      :ok
    else
      {:error, {:rev_mismatch, %{expected: expected, actual: draft.rev, id: draft.doc_id}}}
    end
  end

  def check_confirmation(_, _, _), do: :ok

  # A new draft can be a fork. Seed from the content after record/3 so
  # echoing a stale published column cannot turn it into a locked heading.
  def seed_title(attrs, opts) do
    if opts[:paper_title_intent] == :restore,
      do: attrs["title"],
      else: get_in(attrs, ["content", "title"])
  end

  def source_title(%{doc_id: id, content: content} = doc, "paper") do
    if ReaderTitle.bindings?(content),
      do: doc.title,
      else: ReaderTitle.save_title(content, id)
  end

  def source_title(doc, _), do: Map.get(doc, :title)

  # Compare with the actual draft or fork base. A form can echo an old
  # column on an unrelated edit. A follow-on rename can replace that echo
  # with a private field before we get here.
  def record(%{"content" => content} = attrs, base, opts) when is_map(content) do
    intent = opts[:paper_title_intent]

    cond do
      intent == :restore or ReaderTitle.bindings?(content) ->
        attrs

      intent == :clear ->
        attrs |> Map.put("title", nil) |> Map.put("content", clear(content, base))

      Template.derive_title(%{}, content["blocks"])["title"] != nil ->
        attrs

      intent == {:set, attrs["title"]} and authored?(attrs["title"], base) ->
        Map.put(attrs, "content", record_title(content, attrs["title"], base))

      true ->
        attrs
    end
  end

  def record(attrs, _base, _opts), do: attrs

  defp authored?(title, %{title: title, content: %{"title" => title}}), do: true

  defp authored?(title, %{title: prior}) when is_binary(prior),
    do: String.trim(title) != String.trim(prior)

  defp authored?(_, _), do: true

  # A distinct inner field belongs to the author. Only update a surviving
  # copy when both stored values and the incoming field agree.
  defp record_title(%{"title" => old} = content, title, %{title: old, content: %{"title" => old}})
       when is_binary(old),
       do: Map.put(content, "title", title)

  defp record_title(content, title, _), do: Map.put_new(content, "title", title)

  defp clear(%{"title" => old} = content, %{title: old, content: %{"title" => old}})
       when is_binary(old),
       do: Map.delete(content, "title")

  defp clear(content, _), do: content

  # Keep the body projection in place. Delay the media lookup and card
  # until the fork base, title derivation and template are known.
  def defer_preview(render, content, opts) do
    if opts[:paper_title_intent] in [nil, :restore] or ReaderTitle.bindings?(content),
      do: render,
      else: Map.delete(render, :preview)
  end

  # The column is never a safe preview fallback on its own. A title-less
  # paragraph gets a nil card title and nil fallback alt after a clear.
  def preview(%{"content" => content} = attrs, opts, render_opts) when is_map(content) do
    blocks = content["blocks"]

    cond do
      opts[:paper_title_intent] == :restore or ReaderTitle.bindings?(content) ->
        attrs

      is_list(blocks) ->
        render = put_in(render_opts.(), [:preview, :title], nil)
        Map.put(attrs, "content", Projection.project_preview(content, blocks, render))

      is_map(content["preview"]) ->
        clean = ReaderTitle.clean_preview(content, content["title"], content)
        Map.put(attrs, "content", clean)

      true ->
        attrs
    end
  end

  def preview(attrs, _opts, _render_opts), do: attrs
end

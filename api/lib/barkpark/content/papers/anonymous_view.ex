defmodule Barkpark.Content.Papers.AnonymousView do
  @moduledoc false

  alias Barkpark.Content.{CallerContext, Document, Envelope}

  @doc """
  The anonymous reader's content with the same keys as the stored paper,
  excluding fields hidden by the schema. Returns `%{}` for a non-document.

  Use the schema from `Papers.reader_source_with_schema/3` or
  `Papers.reader_schema/4`. The envelope resolves value references in the
  paper's tenant scope. Restricting it to the original keys keeps system
  fields and promoted titles or blocks out of derived content such as the
  page metadata, BPML labels and goal rail (task-11acb383532d6169).
  """
  @spec content(term(), term()) :: map()
  def content(paper, schema), do: elem(render(paper, schema), 0)

  @doc "The reader's content and visible title fallback for a share card."
  def render(%Document{} = paper, schema) do
    fields = Envelope.render(paper, schema, CallerContext.anonymous())
    {Map.take(fields, Map.keys(paper.content || %{})), fields["title"]}
  end

  def render(_paper, _schema), do: {%{}, nil}

  # The public LiveView already supplies the schema. Standalone published
  # wikilink lookups need the same visibility rules.
  def link_scope(dataset, opts) do
    if opts[:published_only] do
      Keyword.put_new_lazy(opts, :paper_schema, fn ->
        case Barkpark.Content.Schema.get_schema_for_redaction("paper", dataset, opts) do
          {:ok, schema} -> schema
          :error -> nil
        end
      end)
    else
      opts
    end
  end

  # Resolve title matches and pinned labels from the same public fields.
  # Studio supplies no reader schema and keeps its authoring palette.
  def link_targets(rows, opts) do
    case Keyword.fetch(opts, :paper_schema) do
      {:ok, schema} ->
        Enum.map(rows, fn row ->
          {content, title} = render(row, schema)
          %{row | title: title, content: content}
        end)

      :error ->
        rows
    end
  end
end

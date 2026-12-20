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
end

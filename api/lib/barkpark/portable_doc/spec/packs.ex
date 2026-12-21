defmodule Barkpark.PortableDoc.Spec.Packs do
  @moduledoc """
  Decision 0014. A document opts in by name, for example
  `{"packs":["developer-docs","sheets"],"blocks":[{"type":"sheet"}]}`.
  A bare block array has core only. Each pack owns its version. Only core
  and the two optional packs live under the public sync root.
  """

  @core ~w(paragraph heading list blockquote pullquote eyebrow byline ingress divider image
           video figure code diagram equation callout note notes card cards action table
           section columns tabs expandable steps toc footnote)

  @public %{
    "developer-docs" => {"0.1.0", ~w(code-tabs diff filetree api-endpoint terminal asciicast)},
    "data-viz" =>
      {"0.1.0",
       ~w(stat stats stat-grid chart heatmap bar-chart gauge-list pipeline stage lineage duel)}
  }
  @apps %{
    "tasks" =>
      {"0.1.0", ~w(task-list task-detail task-board roadmap status-legend criteria-progress)},
    "agent-chat" =>
      {"0.1.0", ~w(chat-approval chat-plan chat-question chat-thinking chat-todo chat-tool-diff)},
    "schema-fields" =>
      {"0.1.0",
       ~w(field-string field-slug field-text field-boolean field-select
      field-datetime field-color field-image field-reference field-number composite arrayOf codelist localizedText)},
    "papers" => {"0.1.0", ~w(paper-links master-ref embed)},
    "forms" => {"0.1.0", ~w(form questionnaire)},
    "sheets" => {"0.1.0", ~w(sheet)},
    "sport" => {"0.1.0", ~w(route)}
  }

  @all Map.merge(@public, @apps)
  @spec_dir Path.expand("../../../../priv/portable_doc/spec", __DIR__)
  @app_dir Path.expand("../../../../priv/portable_doc_app_packs", __DIR__)

  def core, do: @core
  def public_names, do: Map.keys(@public)
  def names, do: Map.keys(@all)
  def fetch!(name), do: Map.fetch!(@all, name)

  def path(name) when is_map_key(@public, name),
    do: Path.join([@spec_dir, "packs", name <> ".schema.json"])

  def path(name) when is_map_key(@apps, name), do: Path.join(@app_dir, name <> ".schema.json")
end

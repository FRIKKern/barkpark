defmodule Barkpark.PortableDoc.Spec.Fields do
  @moduledoc """
  The fields on each block type, for the published JSON Schema
  (`Barkpark.PortableDoc.Spec`). References resolve before rendering. For rendered blocks,
  `spec_test.exs` fails when this map and the reader disagree on the type set or
  on a type's fields (`ComposeCensus.Reads` reads them off the reader's source).

  A field's shape is a shorthand `Spec` expands: `:string`, `:integer`,
  `:identifier`, `:json_pointer`, `:number`, `:boolean`, `:object`, `:array`, `:any`,
  `:scalar` (string or number), `:inline` (inline nodes), `:block`, `:blocks`, `{:array, shape}`,
  `{:object, %{field => shape}}`, `{:object, %{field => shape}, [required]}`,
  `{:any_of, [shape]}`, `{:integer, min, max}`, `{:enum, [value]}`,
  `{:if_const, field, value, shape}` (an object that must also match `shape`
  when its `field` is `value`; any other object passes), and
  `{:typeless, type}` (that type's fields on a map with no `"type"`, which the
  reader fills in).

  Keys the server injects before rendering (`_render_opts`, `_paper_links`,
  `_code_label`, `_ref_title`) and the read-time `unavailable` marker are not
  authored, so they are not listed.

  Rendered blocks share `common/0`. Set `bleed: true` for full width.
  A `field-ref` stores only its stable identity and target, in block or inline position.

  `aliases/0` maps each spelling the reader rewrites to `{type, set}`: the
  canonical type and the fields the rewrite forces, overriding what is stored.
  The list aliases come from `unordered_list_aliases/0` and
  `ordered_list_aliases/0`, the one table every list reader reads.
  """

  # One frame of a `layout.mode: "place"` section. Its `places` are keyed by
  # child block id, which the schema cannot type: Validate.PlaceLayout checks
  # them, and that exactly one frame has `ref: true`.
  @place_frame {:object,
                %{
                  "cols" => {:integer, 1, 48},
                  "pin" => {:object, %{"by" => :string, "reason" => :string}},
                  "places" => :object,
                  "ref" => :boolean
                }, ["cols"]}

  # A field target starts with a slash. Each tilde must escape a tilde or slash.
  def json_pointer, do: ~r{^/[^~]*(?:~[01][^~]*)*$}

  # Agility's fieldPath accepts dotted identifiers, excluding prototype keys.
  @segment "(?!(?:__proto__|constructor|prototype)(?:\\.|$))[a-zA-Z_][a-zA-Z0-9_-]*"
  @binding_path ~r/^#{@segment}(?:\.#{@segment})*$(?![\s\S])/

  def binding_path, do: @binding_path

  @binding {:object,
            %{
              "field" => :binding_path,
              "mode" => {:enum, ~w(text rich media link value)},
              "fallback" => :string
            }, ["field"]}

  def common,
    do: %{
      "binding" => @binding,
      "bleed" => :boolean,
      "id" => :string,
      "locked" => :boolean,
      "role" => :string
    }

  @fields %{
    "action" => %{"href" => :string, "label" => :string, "priority" => :string},
    "api-endpoint" => %{"method" => :string, "params" => {:array, :object}, "path" => :string},
    "arrayOf" => %{"label" => :string, "value" => :array},
    "asciicast" => %{
      "caption" => :string,
      "poster" => :string,
      "rows" => :integer,
      "src" => :string
    },
    "bar-chart" => %{"bars" => {:array, :object}, "max" => :number, "values" => :boolean},
    "blockquote" => %{
      "attribution" => :string,
      "cite" => :string,
      "content" => :inline,
      "text" => :string
    },
    "byline" => %{"items" => :array, "text" => :string},
    "callout" => %{
      "collapsed" => :boolean,
      "collapsible" => :boolean,
      "content" => :inline,
      "slots" => {:object, %{"body" => :blocks}},
      "text" => :string,
      "title" => :string,
      "tone" => :string
    },
    "card" => %{
      "slots" =>
        {:object,
         %{
           "action" => :blocks,
           "body" => :blocks,
           "media" => {:array, {:any_of, [:block, {:typeless, "image"}]}},
           "title" => :blocks
         }},
      "span" => :integer,
      "tone" => :string
    },
    "cards" => %{"items" => {:array, :object}},
    "chart" => %{
      "annotations" => :object,
      "axes" => :object,
      "caption" => :string,
      "kind" => :string,
      "query" => :object,
      "series" => {:array, :object}
    },
    "chat-approval" => %{
      "approval_status" => :string,
      "summary" => :string,
      "tool_name" => :string
    },
    "chat-plan" => %{"approval_status" => :string, "preview" => :string, "title" => :string},
    "chat-question" => %{"approval_status" => :string, "questions" => {:array, :object}},
    "chat-thinking" => %{"tokens" => :integer},
    "chat-todo" => %{"todos" => {:array, :object}},
    "chat-tool-diff" => %{"input" => :object},
    "code" => %{
      "code" => {:any_of, [:string, :inline]},
      "content" => {:any_of, [:string, :inline]},
      "emphasis" => {:array, :object},
      "lang" => :string,
      "text" => {:any_of, [:string, :inline]},
      "value" => {:any_of, [:string, :inline]}
    },
    "code-tabs" => %{"syncKey" => :string, "tabs" => {:array, :object}},
    "codelist" => %{
      "codelistId" => :string,
      "label" => :string,
      "plugin" => :string,
      "value" => :scalar
    },
    "columns" => %{"columns" => {:array, :blocks}},
    "composite" => %{"fields" => {:array, :object}, "label" => :string, "value" => :object},
    "criteria-progress" => %{"detail" => :string, "rows" => {:array, :object}},
    "diagram" => %{"caption" => :string, "source" => :string},
    "diff" => %{"diff" => :string, "file" => :string, "lang" => :string},
    "divider" => %{},
    "duel" => %{
      "legendA" => :string,
      "legendB" => :string,
      "rows" => {:array, :object},
      "sourceDefault" => :string
    },
    "embed" => %{"target" => :string},
    "equation" => %{"display" => :boolean, "tex" => :string},
    "expandable" => %{
      "blocks" => :blocks,
      "children" => :blocks,
      "open" => :boolean,
      "summary" => :string
    },
    "eyebrow" => %{"content" => :inline, "text" => :string},
    "field-boolean" => %{"label" => :string, "value" => :boolean},
    "field-color" => %{"label" => :string, "value" => :string},
    "field-datetime" => %{"label" => :string, "value" => :string},
    "field-image" => %{"label" => :string, "value" => {:any_of, [:string, :object]}},
    "field-number" => %{"label" => :string, "unit" => :string, "value" => :scalar},
    "field-ref" => %{
      "id" => :identifier,
      "doc_id" => :identifier,
      "doc_type" => :identifier,
      "path" => :json_pointer
    },
    "field-reference" => %{
      "label" => :string,
      "refType" => :string,
      "value" => {:any_of, [:string, :object]}
    },
    "field-select" => %{"label" => :string, "options" => :array, "value" => :scalar},
    "field-slug" => %{"label" => :string, "value" => :string},
    "field-string" => %{"label" => :string, "value" => :string},
    "field-text" => %{"label" => :string, "value" => :string},
    "figure" => %{"caption" => :string, "child" => :block},
    "filetree" => %{"legend" => :string, "text" => :string},
    "footnote" => %{"notes" => {:array, :object}},
    "form" => %{"kind" => :string, "questions" => {:array, :object}},
    "gauge-list" => %{
      "groupBy" => :string,
      "max" => :number,
      "mode" => {:enum, ["share"]},
      "rows" => {:array, :object},
      "snapshot" => :array,
      "title" => :string
    },
    "heading" => %{
      "align" => :string,
      "content" => :inline,
      "level" => {:any_of, [{:integer, 1, 6}, {:enum, ~w(1 2 3 4 5 6)}]},
      "text" => :string
    },
    "heatmap" => %{
      "cells" => {:array, :array},
      "colLabels" => {:array, :string},
      "marginals" => :boolean,
      "max" => :number,
      "mode" => :string,
      "query" => :object,
      "rowLabels" => {:array, :string},
      "values" => :boolean
    },
    "image" => %{"alt" => :string, "height" => :scalar, "src" => :string, "width" => :scalar},
    "ingress" => %{"content" => :inline, "text" => :string},
    "lineage" => %{"nodes" => {:array, :object}, "sourceDefault" => :string},
    "list" => %{
      "items" =>
        {:array,
         {:any_of,
          [
            :inline,
            :scalar,
            {:object,
             %{
               "checked" => :boolean,
               "children" => :blocks,
               "content" => :inline,
               "text" => :string
             }}
          ]}},
      "ordered" => :boolean,
      "start" => :integer,
      "task" => :boolean
    },
    "localizedText" => %{"label" => :string, "languages" => {:array, :string}, "value" => :object},
    "master-ref" => %{"master" => :string, "version" => :string},
    "note" => %{
      "content" => :inline,
      "label" => :string,
      "lead" => :string,
      "slots" => {:object, %{"body" => :blocks, "label" => :blocks, "lead" => :blocks}},
      "text" => :string
    },
    "notes" => %{"items" => {:array, :object}},
    "paper-links" => %{
      "description" => :string,
      "layout" => :string,
      "reasons" => :object,
      "refs" => :array,
      "title" => :string
    },
    "paragraph" => %{"align" => :string, "content" => :inline, "text" => :string},
    "pipeline" => %{"nodes" => {:array, :object}},
    "pullquote" => %{"content" => :inline, "text" => :string},
    "questionnaire" => %{"kind" => :string, "questions" => {:array, :object}},
    "roadmap" => %{
      "end" => :string,
      "query" => :object,
      "scale" => {:array, :string},
      "snapshot" => {:array, :object},
      "start" => :string,
      "today" => :string
    },
    "route" => %{
      "caption" => :string,
      "distance" => :string,
      "duration" => :string,
      "elevation" => :string,
      "polyline" => :string,
      "sport" => :string
    },
    "section" => %{
      "blocks" => :blocks,
      "layout" =>
        {:if_const, "mode", "place",
         {:object,
          %{
            "frames" => {:object, %{"compact" => @place_frame, "wide" => @place_frame}},
            "grid" => {:object, %{"gap" => :string, "row" => :string}},
            "relations" =>
              {:array,
               {:object,
                %{
                  "block" => :string,
                  "blocks" => {:array, :string},
                  "edge" => {:enum, ~w(top bottom left right)},
                  "rel" => {:enum, ~w(lead align)}
                }, ["rel"]}}
          }, ["frames"]}},
      "title" => :string,
      "variant" => :string
    },
    "sheet" => %{
      "ref" => :string,
      "snapshot" => {:object, %{"merges" => {:array, {:array, {:integer, 0, 200_000}}}}},
      "tab" => :integer
    },
    "stage" => %{
      "detail" => :string,
      "files" => :array,
      "kind" => :string,
      "slots" => {:object, %{"detail" => :blocks, "kind" => :blocks, "title" => :blocks}},
      "source" => {:any_of, [:boolean, :string]},
      "title" => :string
    },
    "stat" => %{
      "body" => :string,
      "denom" => :scalar,
      "dots" => :object,
      "label" => :string,
      "max" => :number,
      "query" => :object,
      "source" => :string,
      "spark" => {:array, :number},
      "unit" => :string,
      "value" => :scalar,
      "verdict" => :string
    },
    "stat-grid" => %{"items" => {:array, :object}, "sourceDefault" => :string},
    "stats" => %{"items" => {:array, :object}, "sourceDefault" => :string},
    "status-legend" => %{},
    "steps" => %{
      "steps" =>
        {:array, {:object, %{"blocks" => :blocks, "children" => :blocks, "title" => :string}}}
    },
    "table" => %{
      "cols" => {:array, :object},
      "columns" => :array,
      "head" => :array,
      "headCol" => :boolean,
      "header" => {:any_of, [:boolean, :array]},
      "rows" => :array,
      "spans" => {:array, :object}
    },
    "tabs" => %{"tabs" => {:array, {:object, %{"blocks" => :blocks, "label" => :string}}}},
    "task-board" => %{"query" => :object, "snapshot" => {:array, :object}},
    "task-detail" => %{"query" => :object, "task" => :object},
    "task-list" => %{
      "config" => :object,
      "query" => :object,
      "snapshot" => {:array, :object},
      "title" => :string
    },
    "terminal" => %{
      "blocks" => :blocks,
      "children" => :blocks,
      "footer" => :string,
      "live" => :boolean,
      "title" => :string
    },
    "toc" => %{
      "depth" => {:integer, 1, 6},
      "items" => {:array, :object},
      "numbered" => :boolean,
      "sticky" => :boolean
    },
    "video" => %{
      "captions" => {:array, :object},
      "loop" => :boolean,
      "poster" => :string,
      "src" => :string
    }
  }

  # The list alias names, here and nowhere else: the reader, the BPML parser
  # (`Bpml.ListItems`), the render slots and the GROQ text reader read them
  # from these two lists.
  @unordered_list_aliases ~w(bulletList bullet_list bulleted-list bulleted_list)
  @ordered_list_aliases ~w(numbered_list ordered-list)

  @aliases Map.merge(
             %{
               "tasks" => {"task-list", %{}},
               "h1" => {"heading", %{"level" => 1}},
               "h2" => {"heading", %{"level" => 2}},
               "h3" => {"heading", %{"level" => 3}},
               "quote" => {"blockquote", %{}}
             },
             Map.merge(
               Map.new(@unordered_list_aliases, &{&1, {"list", %{}}}),
               Map.new(@ordered_list_aliases, &{&1, {"list", %{"ordered" => true}}})
             )
           )

  def all, do: @fields

  def aliases, do: @aliases

  @doc "The names the reader draws as an unordered `list`."
  def unordered_list_aliases, do: @unordered_list_aliases

  @doc "The names the reader draws as a `list` with `ordered: true`."
  def ordered_list_aliases, do: @ordered_list_aliases

  @doc "`list` and every alias of it."
  def list_types, do: ["list" | @unordered_list_aliases ++ @ordered_list_aliases]
end

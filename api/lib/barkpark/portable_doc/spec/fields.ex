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
  `{:any_of, [shape]}`, `{:integer, min}`, `{:integer, min, max}`, `{:enum, [value]}`,
  `{:if_const, field, value, shape}` (an object that must also match `shape`
  when its `field` is `value`; any other object passes), and
  `{:typeless, type}` (that type's fields on a map with no `"type"`, which the
  reader fills in).

  Keys the server injects before rendering (`_render_opts`, `_paper_links`,
  `_code_label`, `_ref_title`) and the read-time `unavailable` marker are not
  authored, so they are not listed.

  Rendered blocks share `common/0`. Set `bleed: true` for full width.
  A `field-ref` stores only its stable identity and target, in block or inline position.

  Every field a renderer reads has a shape the schema checks (#27350): an
  item list names its item fields, and a field read against a fixed vocabulary
  is an enum of exactly the values a renderer draws. `inline/0` holds the fields
  of an inline node, which are not a block's: `marks` on a text leaf.

  `aliases/0` maps each spelling the reader rewrites to `{type, set}`: the
  canonical type and the fields the rewrite forces, overriding what is stored.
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

  # One name or a list of names: a filter's labels or statuses.
  @str_or_strs {:any_of, [:string, {:array, :string}]}

  # A column head's words: text, or an array or object holding them (portable-doc
  # reads `text ?? label` as text or as the words of an array).
  @head_text {:any_of, [:string, :array, :object]}

  # The task aggregate a data-viz block resolves (`Barkpark.Tasks.Query.agg_for_query/3`).
  # A time dimension or window needs its `bucket` (`Tasks.Query.norm_dim/1`,
  # `normalize_over/1`); `on` defaults to `inserted_at`.
  @group_dim {:object, %{"bucket" => :string, "on" => :string}, ["bucket"]}
  @task_query {:object,
               %{
                 "agg" => {:object, %{"field" => :string, "op" => :string}},
                 "filter" =>
                   {:object,
                    %{
                      "dataset" => :string,
                      "kind" => :string,
                      "label" => @str_or_strs,
                      "labels" => @str_or_strs,
                      "parent_id" => :string,
                      "status" => @str_or_strs
                    }},
                 "groupBy" =>
                   {:any_of, [:string, @group_dim, {:array, {:any_of, [:string, @group_dim]}}]},
                 "over" =>
                   {:object, %{"bucket" => :string, "last" => {:integer, 1}, "on" => :string},
                    ["bucket"]},
                 "source" => :string
               }}

  # One KPI tile: a `stat` and each item of `stats` (`Render.DataViz.stat_html/1`).
  # `verdict` paints the digits only for the two words the renderers know.
  @stat %{
    "body" => :string,
    "denom" => :scalar,
    "dots" => :object,
    "label" => :string,
    "max" => :number,
    "source" => :string,
    "spark" => {:array, :number},
    "unit" => :string,
    "value" => :scalar,
    "verdict" => {:enum, ~w(loss peace)}
  }

  @stats_item %{@stat | "dots" => {:object, %{"of" => :integer, "on" => :integer}}}

  # A text leaf's marks: a mark name, or an object with its type and attrs
  # (`Render.Inline.apply_marks/3`).
  @marks {:array,
          {:any_of,
           [
             :string,
             {:object, %{"attrs" => :object, "href" => :string, "type" => :string}, ["type"]}
           ]}}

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
      # Ranges `Render.Compose.code_emphasis/1` draws; anything else is dropped.
      "emphasis" =>
        {:array,
         {:object,
          %{
            "from" => {:integer, 1},
            "to" => {:integer, 1},
            "tone" => {:enum, ~w(comment offending fixed)}
          }, ["from", "tone"]}},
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
      "mode" => {:enum, ["calendar"]},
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
    "stat" => Map.put(@stat, "query", @task_query),
    "stat-grid" => %{"items" => {:array, :object}, "sourceDefault" => :string},
    "stats" => %{"items" => {:array, {:object, @stats_item}}, "sourceDefault" => :string},
    "status-legend" => %{},
    "steps" => %{
      "steps" =>
        {:array, {:object, %{"blocks" => :blocks, "children" => :blocks, "title" => :string}}}
    },
    # `Render.Compose` reads `cols` for column types and widths, `columns` as a
    # head (strings, `{text}` or `{key, label}` records) and `spans` as merges.
    "table" => %{
      "cols" =>
        {:array,
         {:object, %{"type" => {:enum, ~w(text num delta spark)}, "width" => {:integer, 1}}}},
      "columns" =>
        {:array,
         {:any_of,
          [
            :string,
            :number,
            :boolean,
            {:object, %{"key" => :string, "label" => @head_text, "text" => @head_text}}
          ]}},
      "head" => :array,
      "headCol" => :boolean,
      "header" => {:any_of, [:boolean, :array]},
      "rows" => :array,
      "spans" =>
        {:array,
         {:object,
          %{
            "col" => {:integer, 0},
            "colspan" => {:integer, 1},
            "row" => {:integer, 0},
            "rowspan" => {:integer, 1}
          }, ["row", "col"]}}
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

  @aliases %{
    "tasks" => {"task-list", %{}},
    "bulletList" => {"list", %{}},
    "bullet_list" => {"list", %{}},
    "bulleted-list" => {"list", %{}},
    "bulleted_list" => {"list", %{}},
    "h1" => {"heading", %{"level" => 1}},
    "h2" => {"heading", %{"level" => 2}},
    "h3" => {"heading", %{"level" => 3}},
    "numbered_list" => {"list", %{"ordered" => true}},
    "ordered-list" => {"list", %{"ordered" => true}},
    "quote" => {"blockquote", %{}}
  }

  def all, do: @fields

  @doc "The fields of an inline node, beside its `type` and `children`."
  def inline, do: %{"marks" => @marks}

  def aliases, do: @aliases
end

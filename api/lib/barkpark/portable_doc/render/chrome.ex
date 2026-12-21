defmodule Barkpark.PortableDoc.Render.Chrome do
  @moduledoc """
  The renderer's own words — chrome, never author content — in the render's
  locale (task-8e96278fc4ee7097).

  `strings/0` is the ONE word list: each key is the English text the renderer
  emits (the msgid, byte for byte), each value its translation in the current
  gettext locale. `Render.in_locale/2` builds the map once per render and puts
  it on the process; emitters call `t/1,2`, which answers the English key when
  no map is set — so a render without `:locale` is byte-identical to before.

  The @barkpark/react mirror takes the same map as its `strings` option, keyed
  by the same English text, and the nb pd-parity golden stores this map so both
  renderers are checked against one Norwegian.

  `%{name}` slots are filled by `t/2` after lookup, in both renderers.

  The words live in their own gettext domain, `portable_doc`
  (`priv/gettext/portable_doc.pot`), and nothing else does: the golden pack's
  stamp hashes that domain alone, so a Studio string never restamps the pack
  (#36632). A new chrome word is a `dgettext("portable_doc", …)` here.
  """
  use Gettext, backend: BarkparkWeb.Gettext

  @key :barkpark_pd_chrome

  @doc "Every chrome word, English key => translation in the current locale."
  def strings do
    %{
      # forms
      "Recommendation: " => dgettext("portable_doc", "Recommendation: "),
      "Yes" => dpgettext("portable_doc", "answer", "Yes"),
      "No" => dpgettext("portable_doc", "answer", "No"),
      # field rows
      "No image" => dgettext("portable_doc", "No image"),
      # tasks, task detail, task board, roadmap
      "No tasks yet." => dgettext("portable_doc", "No tasks yet."),
      "tasks unavailable — the Tasks plugin is not loaded" =>
        dgettext("portable_doc", "tasks unavailable — the Tasks plugin is not loaded"),
      "No matching tasks." => dgettext("portable_doc", "No matching tasks."),
      "created %{when}" => dgettext("portable_doc", "created %{when}", when: "%{when}"),
      "updated %{when}" => dgettext("portable_doc", "updated %{when}", when: "%{when}"),
      "Criteria · %{met}/%{total}" =>
        dgettext("portable_doc", "Criteria · %{met}/%{total}", met: "%{met}", total: "%{total}"),
      "blocks %{n} task" => dgettext("portable_doc", "blocks %{n} task", n: "%{n}"),
      "blocks %{n} tasks" => dgettext("portable_doc", "blocks %{n} tasks", n: "%{n}"),
      "blocked by %{n}" => dgettext("portable_doc", "blocked by %{n}", n: "%{n}"),
      "Dependencies" => dgettext("portable_doc", "Dependencies"),
      "Children" => dgettext("portable_doc", "Children"),
      "Papers" => dgettext("portable_doc", "Papers"),
      "%{label} · %{done}/%{total} done" =>
        dgettext("portable_doc", "%{label} · %{done}/%{total} done",
          label: "%{label}",
          done: "%{done}",
          total: "%{total}"
        ),
      "… and %{n} more" => dgettext("portable_doc", "… and %{n} more", n: "%{n}"),
      "in flight" => dgettext("portable_doc", "in flight"),
      "DRAFT" => dgettext("portable_doc", "DRAFT"),
      "No roadmap items." => dgettext("portable_doc", "No roadmap items."),
      "No schedule to place these items on." =>
        dgettext("portable_doc", "No schedule to place these items on."),
      "not scheduled" => dgettext("portable_doc", "not scheduled"),
      # field rows, composites, terminal, paper links
      "live" => dgettext("portable_doc", "live"),
      "Explore the work" => dgettext("portable_doc", "Explore the work"),
      "Why it matters:" => dgettext("portable_doc", "Why it matters:"),
      "rev %{n}" => dgettext("portable_doc", "rev %{n}", n: "%{n}"),
      "Live edition" => dgettext("portable_doc", "Live edition"),
      "Edition" => dgettext("portable_doc", "Edition"),
      # callout tone fallbacks, checklist boxes, master refs, inline chips, sheets
      "Info" => dgettext("portable_doc", "Info"),
      "Success" => dgettext("portable_doc", "Success"),
      "Warning" => dgettext("portable_doc", "Warning"),
      "Danger" => dgettext("portable_doc", "Danger"),
      "Neutral" => dgettext("portable_doc", "Neutral"),
      "Loss" => dgettext("portable_doc", "Loss"),
      "Peace" => dgettext("portable_doc", "Peace"),
      "Done" => dgettext("portable_doc", "Done"),
      "To do" => dgettext("portable_doc", "To do"),
      "Linked master" => dgettext("portable_doc", "Linked master"),
      "Master unavailable" => dgettext("portable_doc", "Master unavailable"),
      "criteria unavailable" => dgettext("portable_doc", "criteria unavailable"),
      "Accept new baseline: update the pinned literal to the current value" =>
        dgettext(
          "portable_doc",
          "Accept new baseline: update the pinned literal to the current value"
        ),
      "accept" => dgettext("portable_doc", "accept"),
      # equations, media links (email), data viz
      "equation — no tex source" => dgettext("portable_doc", "equation — no tex source"),
      "Terminal recording" => dgettext("portable_doc", "Terminal recording"),
      "Watch the video" => dgettext("portable_doc", "Watch the video"),
      "%{kind} — no data" => dgettext("portable_doc", "%{kind} — no data", kind: "%{kind}"),
      "less" => dgettext("portable_doc", "less"),
      "more" => dgettext("portable_doc", "more"),
      "series %{n}" => dgettext("portable_doc", "series %{n}", n: "%{n}"),
      "now %{value}" => dgettext("portable_doc", "now %{value}", value: "%{value}"),
      "(none)" => dgettext("portable_doc", "(none)"),
      "Total" => dgettext("portable_doc", "Total"),
      "route track" => dgettext("portable_doc", "route track"),
      "Open the paper to see the live chart." =>
        dgettext("portable_doc", "Open the paper to see the live chart."),
      "Open the paper to see the live progress." =>
        dgettext("portable_doc", "Open the paper to see the live progress."),
      # the data-viz source stamp (task-c5c0f4fa42848256)
      "Source" => dpgettext("portable_doc", "data source", "Source"),
      "Sources" => dpgettext("portable_doc", "data source", "Sources"),
      # stat trial dots: "2 of 10" (pe-bl-stat-tile-dots)
      "%{on} of %{total}" =>
        dgettext("portable_doc", "%{on} of %{total}", on: "%{on}", total: "%{total}"),
      "Sheet truncated — showing the first %{n} rows" =>
        dgettext("portable_doc", "Sheet truncated — showing the first %{n} rows", n: "%{n}"),
      "Table too large to show" => dgettext("portable_doc", "Table too large to show"),
      "Nested too deep to show" => dgettext("portable_doc", "Nested too deep to show"),
      # task status vocabulary (design/status-manifest.json labels)
      "open" => dpgettext("portable_doc", "task status", "open"),
      "ready" => dpgettext("portable_doc", "task status", "ready"),
      "in progress" => dpgettext("portable_doc", "task status", "in progress"),
      "blocked" => dpgettext("portable_doc", "task status", "blocked"),
      "done" => dpgettext("portable_doc", "task status", "done"),
      "cancelled" => dpgettext("portable_doc", "task status", "cancelled"),
      "considering" => dpgettext("portable_doc", "task status", "considering"),
      "researching" => dpgettext("portable_doc", "task status", "researching"),
      # task status meanings (the legend gloss, same manifest)
      "backlog — not ready yet" => dgettext("portable_doc", "backlog — not ready yet"),
      "unchecked — claim it now" => dgettext("portable_doc", "unchecked — claim it now"),
      "being worked right now" => dgettext("portable_doc", "being worked right now"),
      "something is required first" => dgettext("portable_doc", "something is required first"),
      "complete" => dgettext("portable_doc", "complete"),
      "abandoned or superseded" => dgettext("portable_doc", "abandoned or superseded"),
      "a candidate being weighed" => dgettext("portable_doc", "a candidate being weighed"),
      "under active investigation" => dgettext("portable_doc", "under active investigation")
    }
  end

  @doc "Run `fun` with the chrome map for the current gettext locale on the process."
  def with_strings(fun) when is_function(fun, 0) do
    prev = Process.get(@key)
    Process.put(@key, strings())

    try do
      fun.()
    after
      if prev, do: Process.put(@key, prev), else: Process.delete(@key)
    end
  end

  @doc "The chrome word `english` in the render's locale (English when none is set)."
  def t(english, vars \\ []) when is_binary(english) do
    template =
      case Process.get(@key) do
        %{} = map -> Map.get(map, english, english)
        _ -> english
      end

    Enum.reduce(vars, template, fn {k, v}, acc ->
      String.replace(acc, "%{#{k}}", to_string(v))
    end)
  end
end

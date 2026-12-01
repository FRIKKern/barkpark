defmodule BarkparkWeb.Studio.StudioLive.Shared.WallText do
  @moduledoc """
  The publish wall's refusal, said in the page's locale for the Studio's
  flashes and the desk's bulk summary (`Shared.format_wall_details/1`).
  Moved out of `StudioLive.Shared`, which is over its size budget.

  The label spine (`Barkpark.Content.LabelSpine`) words each refusal as a
  `%{field, rule, fix}` map in English, and the API's 422 body keeps those
  words. Here each rule the spine can break has its own msgid, and the numbers,
  the entry index and the tag it named are read back out of its English
  (task-235ae87650420855). The translation is used only when its English
  msgids give back the spine's rule and fix exactly; a rule this module does
  not know, or a reworded rule or fix, falls back to the spine's English,
  never to nothing and never to a stale translation.
  `wall_text_locale_test.exs` counts the spine's `fail(` sites to catch a new
  rule.
  The field stays as the spine names it: it is the document's key.
  """

  use Gettext, backend: BarkparkWeb.Gettext

  @doc """
  One flash-sized line for the wall's details: a `%{field, rule, fix}` map or
  a list of them, an unknown-tag payload, or a near-duplicate payload. Any
  other shape is inspected, so a shape drift degrades loudly.
  """
  @spec detail(term()) :: String.t()
  def detail(details) when is_list(details), do: Enum.map_join(details, " · ", &detail/1)

  # The E3 tag-registry rejection (authoring-excellence D80/D81): each
  # unregistered tag names itself with its best-first trgm suggestions. Bounded
  # upstream (≤12 names, ≤3 suggestions each), so nothing is truncated here.
  # Before the generic `%{}` clause: this payload has no field/rule/fix.
  def detail(%{unknown: unknown, suggestions: suggestions})
      when is_list(unknown) and is_map(suggestions) do
    Enum.map_join(unknown, " · ", fn name ->
      case Map.get(suggestions, name, []) do
        [] ->
          gettext("unknown tag '%{name}'", name: name)

        names ->
          gettext("unknown tag '%{name}' — did you mean %{names}?",
            name: name,
            names: Enum.map_join(names, ", ", &"'#{&1}'")
          )
      end
    end)
  end

  # The E4 dedup rejection (authoring-excellence D81): the payload's `:message`
  # is fixed prose without the incumbent's id, so the line is composed from
  # `:duplicate_of`. `:similar`/`:advise` are uncapped upstream and not shown.
  def detail(%{duplicate_of: incumbent}) when is_binary(incumbent) do
    gettext(
      "duplicate of %{id} — extend that document, or declare content.supersedes: " <>
        "\"%{id}\" if this one replaces it",
      id: incumbent
    )
  end

  # `detail[key]` raises on a struct (a changeset), as it always did: that is
  # not a render path (shared_nonwall_rejection_test).
  def detail(%{} = detail) do
    field = text(detail, :field)
    rule = text(detail, :rule)
    fix = text(detail, :fix)

    case {field, rule, fix} do
      {nil, nil, nil} ->
        inspect(detail)

      _ ->
        {rule, fix} = (rule && fix && localised(rule, fix)) || {rule, fix}
        Enum.join(Enum.reject([field, rule, fix], &is_nil/1), " — ")
    end
  end

  def detail(other), do: inspect(other)

  defp text(detail, key) do
    case detail[key] || detail[to_string(key)] do
      value when is_binary(value) and value != "" -> value
      _ -> nil
    end
  end

  # `{rule, fix}` in the page's locale, or nil, and then the spine's English
  # stands. Only when the same msgids, said in English, give back the spine's
  # rule and fix byte for byte: a reworded rule or fix (a new sentence, a lost
  # number, entry or tag) is never said with an old translation.
  defp localised(rule, fix) do
    english = Gettext.with_locale(BarkparkWeb.Gettext, "en", fn -> spine(rule, fix) end)
    if english == {rule, fix}, do: spine(rule, fix)
  catch
    :reworded -> nil
  end

  # One clause per rule in `LabelSpine`, in its order.
  defp spine(rule, fix) do
    i = entry(fix)

    cond do
      rule == "Content must be a map." ->
        {gettext("Content must be a map."), gettext("Publish a document with a content object.")}

      rule == "`tags` must be an array of {tag, strength, rationale} objects." ->
        {gettext("`tags` must be an array of {tag, strength, rationale} objects."),
         gettext("Provide tags as a JSON array of objects, not a scalar.")}

      n = match(~r/^A description must be non-trivial \(at least (\d+) characters\)\.$/, rule) ->
        {gettext("A description must be non-trivial (at least %{n} characters).", n: n),
         gettext("Write a description that summarizes the document in a sentence or two.")}

      rule == "A published document requires a description." ->
        {gettext("A published document requires a description."),
         gettext("Add a `description` string of at least %{n} characters.",
           n: need(match(~r/at least (\d+) characters/, fix))
         )}

      rule == "A published document requires a `tags` array." ->
        [min, max] = need(matches(~r/^Add (\d+)–(\d+) weighted tags/, fix))

        {gettext("A published document requires a `tags` array."),
         gettext("Add %{min}–%{max} weighted tags: [{tag, strength, rationale}].",
           min: min,
           max: max
         )}

      n = match(~r/^A published document needs at least (\d+) tag\.$/, rule) ->
        {gettext("A published document needs at least %{n} tag.", n: n),
         gettext("Add at least %{n} weighted tag before publishing.", n: n)}

      m = matches(~r/^A document may carry at most (\d+) tags \(got (\d+)\)\.$/, rule) ->
        [max, got] = m

        {gettext("A document may carry at most %{max} tags (got %{got}).", max: max, got: got),
         gettext("Keep the %{max} strongest tags; drop the rest.", max: max)}

      rule == "Each tag must be a {tag, strength, rationale} object." ->
        {gettext("Each tag must be a {tag, strength, rationale} object."),
         gettext("Replace entry #%{i} with an object carrying tag, strength and rationale.",
           i: need(i)
         )}

      rule == "A tag must match ^[a-z0-9-]+$ (lowercase letters, digits, hyphens)." ->
        {gettext("A tag must match ^[a-z0-9-]+$ (lowercase letters, digits, hyphens)."),
         gettext("Rewrite tag #%{i} %{tag} using only a-z, 0-9 and hyphens.",
           i: need(i),
           tag: need(match(~r/^Rewrite tag #\d+ (.*) using only/, fix))
         )}

      rule == "Each tag entry requires a `tag` string." ->
        {gettext("Each tag entry requires a `tag` string."),
         gettext("Add a `tag` string to entry #%{i}.", i: need(i))}

      m = matches(~r/^Strength must be an integer (\d+)–(\d+) \(got (-?\d+)\)\.$/, rule) ->
        [min, max, got] = m

        {gettext("Strength must be an integer %{min}–%{max} (got %{got}).",
           min: min,
           max: max,
           got: got
         ),
         gettext("Set entry #%{i} strength within %{min}–%{max}.", i: need(i), min: min, max: max)}

      m = matches(~r/^Strength must be an integer (\d+)–(\d+)\.$/, rule) ->
        [min, max] = m

        {gettext("Strength must be an integer %{min}–%{max}.", min: min, max: max),
         gettext("Set entry #%{i} strength to a whole number between %{min} and %{max}.",
           i: need(i),
           min: min,
           max: max
         )}

      n = match(~r/^A rationale must be at least (\d+) characters — it calibrates/, rule) ->
        {gettext("A rationale must be at least %{n} characters — it calibrates the strength.",
           n: n
         ),
         gettext("Explain in entry #%{i} why this tag earns its strength (≥%{n} chars).",
           i: need(i),
           n: n
         )}

      rule == "Each tag entry requires a `rationale` string." ->
        {gettext("Each tag entry requires a `rationale` string."),
         gettext("Add a `rationale` (≥%{n} chars) to entry #%{i}.",
           n: need(match(~r/\(≥(\d+) chars\)/, fix)),
           i: need(i)
         )}

      String.starts_with?(rule, "Every tag must carry a distinct strength") ->
        {gettext(
           "Every tag must carry a distinct strength (ties are ambiguous — the main tag " <>
             "is the unique maximum)."
         ),
         gettext(
           "Nudge tied strengths apart so each tag has its own weight and one tag is " <>
             "clearly primary."
         )}

      rule == "A document may not carry the same tag twice." ->
        {gettext("A document may not carry the same tag twice."),
         gettext("Remove the duplicate tag; keep the single entry with the strength you mean.")}

      true ->
        nil
    end
  end

  defp entry(fix), do: match(~r/#(\d+)/, fix)

  defp need(nil), do: throw(:reworded)
  defp need(value), do: value

  defp match(regex, text) do
    case Regex.run(regex, text, capture: :all_but_first) do
      [value] -> value
      _ -> nil
    end
  end

  defp matches(regex, text), do: Regex.run(regex, text, capture: :all_but_first)
end

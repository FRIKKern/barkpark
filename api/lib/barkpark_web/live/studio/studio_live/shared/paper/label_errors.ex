defmodule BarkparkWeb.Studio.StudioLive.Shared.Paper.LabelErrors do
  @moduledoc false
  alias BarkparkWeb.Studio.StudioLive.Shared

  # The wall's tag refusals in the sidebar's own words (task-3a5b9cda74564d1c):
  # the UI calls them Labels and has no `{tag, strength, rationale}` anywhere.
  # Every other refusal keeps the shared plain-language formatter.
  @doc false
  def paper_wall_copy(details) when is_list(details),
    do: details |> Enum.map(&paper_wall_copy/1) |> Enum.join(" · ")

  def paper_wall_copy(%{} = detail) do
    field = Map.get(detail, :field) || Map.get(detail, "field")
    rule = to_string(Map.get(detail, :rule) || Map.get(detail, "rule") || "")

    cond do
      field != "tags" ->
        Shared.format_wall_details(detail)

      rule =~ ~r/requires a `tags` array|at least \d+ tag/ ->
        "a paper needs at least one label. Add one in the Labels section: a registered label, a strength from 1 to 100 and a short reason."

      rule =~ "at most" ->
        "Labels — " <> labels_words(rule) <> " Remove the weakest in the Labels section."

      true ->
        "Labels — " <> labels_words(rule)
    end
  end

  def paper_wall_copy(other), do: Shared.format_wall_details(other)

  defp labels_words(text) do
    text
    |> String.replace("`", "")
    |> String.replace("{tag, strength, rationale}", "label with a strength and a reason")
    |> String.replace("rationale", "reason")
    |> String.replace(~r/\btags\b/, "labels")
    |> String.replace(~r/\btag\b/, "label")
  end

  @doc false
  def unknown_label_copy(%{unknown: unknown} = payload, socket) when is_list(unknown) do
    suggestions = Map.get(payload, :suggestions, %{})

    remedy =
      if BarkparkWeb.Studio.Caps.admin_affordance?(socket.assigns[:caps]),
        do: "register it from the Labels section, or pick a registered one",
        else: "pick a registered one from the Labels suggestions, or ask an admin to add it"

    names =
      Enum.map_join(unknown, " · ", fn name ->
        case Map.get(suggestions, name, []) do
          [] ->
            "“#{name}” is not a registered label"

          near ->
            "“#{name}” is not a registered label (did you mean #{Enum.map_join(near, ", ", &"“#{&1}”")}?)"
        end
      end)

    names <> " — " <> remedy <> "."
  end

  def unknown_label_copy(payload, _socket), do: Shared.format_wall_details(payload)
end

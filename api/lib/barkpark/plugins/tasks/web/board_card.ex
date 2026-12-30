defmodule Barkpark.Plugins.Tasks.Web.BoardCard do
  @moduledoc false

  use Phoenix.Component

  # The same task can appear in several label lanes. Key each copy by its
  # lane as well as its task, even when two labels differ only in punctuation.
  def lane_id(:all), do: "all"
  def lane_id(nil), do: "none"
  def lane_id(key), do: "lane-" <> Base.url_encode64(to_string(key), padding: false)

  def id(card, lane \\ :all), do: "bp-card-#{lane_id(lane)}.#{card.doc_id}"

  def name(card) do
    if String.trim(card.title || "") == "", do: card.doc_id, else: card.title
  end

  attr :card, :map, required: true
  attr :action, :string, values: ~w(peek expand), default: "peek"
  attr :expanded, :boolean, default: false

  # Expanded cards already have a Details button in the header.
  def title(%{expanded: true} = assigns) do
    ~H"""
    <%= name(@card) %>
    """
  end

  def title(assigns) do
    ~H"""
    <button
      type="button"
      class={["bp-open", @action == "peek" && "bp-title"]}
      data-role={@action == "peek" && "card-title"}
      data-card-open
      aria-label={name(@card)}
      phx-click={@action}
      phx-value-task={@card.doc_id}
    ><%= name(@card) %></button>
    """
  end

  # Load on the first paint and on LiveView navigation from the task list.
  # A module registers its listeners only once per page.
  def script(assigns) do
    ~H"""
    <script
      type="module"
      data-phx-runtime-hook="BoardCards"
      src={BarkparkWeb.StaticAssets.path("bp-board-cards.js")}
    ></script>
    """
  end
end

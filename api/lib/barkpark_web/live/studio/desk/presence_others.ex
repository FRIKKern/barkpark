defmodule BarkparkWeb.Studio.Desk.PresenceOthers do
  @moduledoc """
  The other people in the open document, each at the field they are in, for
  `bp-desk-presence.js` to draw (task-0f177cafe17f0fed): their avatar on that
  field, and the TanStack Studio's above/below hint (`PresenceHints`) when the
  field is scrolled out of view. The editing pane carries it as
  `data-desk-others`.

  One entry per person and field (two tabs in one field are one), in the
  order they came; not this person; only someone in a field
  (`LiveRefresh.put_field/3`, a path `Desk.PresenceField` already read
  against the schema). An entry is `%{"k", "n", "i", "c", "f"}`: a key that
  stands for the person without naming their account, the name, its
  initials, the colour, the path.
  """

  alias Barkpark.Content
  alias BarkparkWeb.Studio.Desk.DocStatus
  alias BarkparkWeb.Studio.PresenceState

  @color ~r/\A#[0-9A-Fa-f]{3,8}\z/

  @doc "The others as `data-desk-others`' JSON, or nil when nobody else is in a field here."
  @spec encode(map()) :: String.t() | nil
  def encode(assigns) do
    case list(assigns) do
      [] -> nil
      others -> Jason.encode!(others)
    end
  end

  @doc "The others as a list of entries (see the moduledoc)."
  @spec list(map()) :: [map()]
  def list(%{editor_doc: %{doc_id: doc_id}} = assigns) when is_binary(doc_id) do
    id = Content.published_id(doc_id)
    me = assigns[:user_id]

    for(
      p <- assigns[:presences] || [],
      p.doc_id == id and Map.get(p, :dataset) == assigns[:dataset],
      is_nil(me) or Map.get(p, :user_id) != me,
      field = Map.get(p, :field),
      is_binary(field) and field != "",
      do: entry(p, field)
    )
    |> Enum.uniq_by(&{&1["k"], &1["f"]})
  end

  def list(_assigns), do: []

  defp entry(p, field) do
    name = Map.get(p, :name) || "User"
    color = Map.get(p, :color)

    %{
      "k" => Integer.to_string(:erlang.phash2(Map.get(p, :user_id) || p)),
      "n" => name,
      "i" => DocStatus.initials(name),
      # The colour comes from the browser (`user_color`): one that is no hex
      # colour is the person's own from the presence palette.
      "c" =>
        if(is_binary(color) and color =~ @color,
          do: color,
          else: PresenceState.pick_color(to_string(Map.get(p, :user_id)))
        ),
      "f" => field
    }
  end
end

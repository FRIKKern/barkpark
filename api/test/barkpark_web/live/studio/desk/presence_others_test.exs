defmodule BarkparkWeb.Studio.Desk.PresenceOthersTest do
  @moduledoc "`Desk.PresenceOthers`: who the editing pane draws, and what it says about them."
  use ExUnit.Case, async: true

  alias BarkparkWeb.Studio.Desk.PresenceOthers

  defp p(user, doc, field, extra \\ %{}),
    do:
      Map.merge(
        %{
          user_id: user,
          doc_id: doc,
          dataset: "ds",
          name: "N " <> user,
          color: "#10b981",
          field: field
        },
        extra
      )

  defp assigns(presences),
    do: %{editor_doc: %{doc_id: "drafts.d1"}, dataset: "ds", user_id: "me", presences: presences}

  test "the others in this document and dataset, each in a field, one per person and field" do
    list =
      PresenceOthers.list(
        assigns([
          p("me", "d1", "title"),
          p("u1", "d1", "title"),
          p("u1", "d1", "title"),
          p("u1", "d1", "excerpt"),
          p("u2", "d1", nil),
          p("u3", "d2", "title"),
          p("u4", "d1", "title", %{dataset: "other"})
        ])
      )

    assert Enum.map(list, & &1["f"]) == ["title", "excerpt"]
    assert Enum.all?(list, &(&1["n"] == "N u1" and &1["i"] == "NU"))
    refute hd(list)["k"] =~ "u1", "the key does not carry the account id"
    assert PresenceOthers.encode(assigns([p("me", "d1", "title")])) == nil
  end

  test "a colour that is no hex colour is the person's palette colour" do
    [entry] =
      PresenceOthers.list(assigns([p("u1", "d1", "title", %{color: "red;background:url(x)"})]))

    assert entry["c"] =~ ~r/\A#[0-9A-Fa-f]{3,8}\z/
    assert entry["c"] == BarkparkWeb.Studio.PresenceState.pick_color("u1")
  end
end

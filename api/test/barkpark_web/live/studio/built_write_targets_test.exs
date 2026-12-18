defmodule BarkparkWeb.Studio.BuiltWriteTargetsTest do
  @moduledoc """
  #27096 review: the fields a built write of several (Paste document) is a
  change of. The hold (`HeldFields`) and the save read the same keys: each
  named once, and an empty `:targets` is no list of its own, so both fall
  back to the `_target`. A write of no fields writes nothing.
  """
  use ExUnit.Case, async: true

  alias BarkparkWeb.Studio.Desk.DocUndo
  alias BarkparkWeb.Studio.StudioLive.Handlers.Fields

  @schema %{fields: [%{"name" => "title", "type" => "string"}]}

  test "a field named twice is one target" do
    params = %{"doc" => %{"a" => 1, "b" => 2}, :targets => ["a", "b", "a"]}

    assert Fields.built_keys(params, @schema) == {["a", "b"], %{"doc" => %{"a" => 1, "b" => 2}}}
  end

  test "an empty :targets falls back to the _target, as no :targets does" do
    base = %{"doc" => %{"title" => "T"}, "_target" => ["doc", "title"]}

    assert Fields.built_keys(Map.put(base, :targets, []), @schema) == {["title"], base}
    assert Fields.built_keys(base, @schema) == {["title"], base}
    assert Fields.built_keys(%{:targets => [], "doc" => %{}}, @schema) == {[], %{"doc" => %{}}}
  end

  test "a write of no fields writes nothing" do
    socket = %Phoenix.LiveView.Socket{}
    assert DocUndo.write_built_all([], %{}, socket) == {:noreply, socket}
  end
end

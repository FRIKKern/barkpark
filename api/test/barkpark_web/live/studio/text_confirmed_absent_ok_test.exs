defmodule BarkparkWeb.Studio.TextConfirmedAbsentOkTest do
  @moduledoc """
  task-c517e7ac492f9fe7 (#29140): on a rejoined socket a top-level rich
  text post is read against the store only when the page's digest is the
  store's (`TextConfirmed.rejoin_seen/4`). The store's digest of a value
  that is not HTML, blocks or nil is nil, and a page with no digest for the
  field gave nil as well: the two matched, and the post read as typed on the
  store instead of held.
  """
  use ExUnit.Case, async: true

  alias BarkparkWeb.Studio.StudioLive.Handlers.TextConfirmed

  @name "doc[body]"

  defp socket,
    do: %Phoenix.LiveView.Socket{
      assigns: %{__changed__: %{}, editor_rt_rejoin: MapSet.new([@name])}
    }

  defp seen(oks), do: Jason.encode!(%{"v" => 2, "ok" => oks})

  for {label, stored} <- [map: %{"_type" => "block"}, integer: 7, atom: :other] do
    test "a #{label} stored value, no ok for the field: held" do
      assert TextConfirmed.rejoin_seen(socket(), @name, unquote(Macro.escape(stored)), seen(%{})) ==
               :unknown

      assert TextConfirmed.rejoin_seen(socket(), @name, unquote(Macro.escape(stored)), nil) ==
               :unknown
    end

    test "a #{label} stored value, an ok of null for the field: held" do
      assert TextConfirmed.rejoin_seen(
               socket(),
               @name,
               unquote(Macro.escape(stored)),
               seen(%{@name => nil})
             ) == :unknown
    end
  end

  test "control: the page's ok is the store's digest: read against the store" do
    stored = [%{"_type" => "block", "_key" => "a", "children" => []}]
    drawn = TextConfirmed.digest(BarkparkWeb.Components.Fields.CompositeField.drawn_html(stored))
    assert TextConfirmed.rejoin_seen(socket(), @name, stored, seen(%{@name => drawn})) == stored
  end

  test "control: an empty store the page drew empty: read against the store" do
    assert TextConfirmed.rejoin_seen(
             socket(),
             @name,
             nil,
             seen(%{@name => TextConfirmed.digest("")})
           ) ==
             nil
  end

  test "control: an empty store the page never drew: its first words are written" do
    assert TextConfirmed.rejoin_seen(socket(), @name, nil, seen(%{})) == nil
  end

  test "an ok for another value of a nil store: held" do
    assert TextConfirmed.rejoin_seen(socket(), @name, nil, seen(%{@name => "0000000000000000"})) ==
             :unknown
  end
end

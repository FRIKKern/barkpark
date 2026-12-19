defmodule BarkparkWeb.Studio.KeyOnceTest do
  @moduledoc """
  `KeyOnce.only_once/2` (task-31d1e52f7d9ad65c): a `_key` the post gives two
  rows of a list is stored once, unless the form buffer already holds it
  that many times (#26263 follow-up: rows that already shared a key were
  dropped on every edit).
  """
  use ExUnit.Case, async: true
  alias BarkparkWeb.Studio.StudioLive.KeyOnce

  defp row(key, note), do: %{"_key" => key, "_type" => "row", "note" => note}

  defp notes(%{"doc" => %{"rows" => rows}}) when is_map(rows),
    do: rows |> Enum.sort_by(&String.to_integer(elem(&1, 0))) |> Enum.map(&elem(&1, 1)["note"])

  defp notes(%{"doc" => %{"rows" => rows}}), do: Enum.map(rows, & &1["note"])

  test "a key the post gives two rows, the form one: the first row is kept" do
    form = %{"rows" => [row("k0", "a"), row("k1", "b")]}
    params = %{"doc" => %{"rows" => %{"0" => row("k0", "first"), "1" => row("k0", "second")}}}

    assert notes(KeyOnce.only_once(params, form)) == ["first"]
  end

  test "a key two rows of the form already share: both rows are kept" do
    form = %{"rows" => [row("k", "a"), row("k", "b")]}
    params = %{"doc" => %{"rows" => %{"0" => row("k", "a X"), "1" => row("k", "b")}}}

    assert notes(KeyOnce.only_once(params, form)) == ["a X", "b"]
  end

  test "a folded list keeps the form's shared rows and drops a third copy" do
    form = %{"rows" => [row("k", "a"), row("k", "b")]}
    params = %{"doc" => %{"rows" => [row("k", "a"), row("k", "b"), row("k", "c")]}}

    assert notes(KeyOnce.only_once(params, form)) == ["a", "b"]
  end

  test "rows with no key or a blank one are left as they are" do
    params = %{
      "doc" => %{"rows" => [%{"note" => "x"}, %{"note" => "x"}, row("", "y"), row("", "y")]}
    }

    assert notes(KeyOnce.only_once(params, %{})) == ["x", "x", "y", "y"]
  end

  test "a nested list is read too" do
    form = %{"sections" => [%{"_key" => "s", "items" => [row("i", "a")]}]}

    params = %{
      "doc" => %{
        "sections" => %{
          "0" => %{"_key" => "s", "items" => %{"0" => row("i", "a"), "1" => row("i", "b")}}
        }
      }
    }

    assert KeyOnce.only_once(params, form)["doc"]["sections"]["0"]["items"] == %{
             "0" => row("i", "a")
           }
  end

  test "one list's shared key allows no repeat in another list" do
    form = %{"rows" => [row("k", "a"), row("k", "b")], "more" => [row("k", "m")]}

    params = %{
      "doc" => %{
        "rows" => %{"0" => row("k", "a"), "1" => row("k", "b")},
        "more" => %{"0" => row("k", "m"), "1" => row("k", "made up")}
      }
    }

    doc = KeyOnce.only_once(params, form)["doc"]
    assert doc["rows"] == %{"0" => row("k", "a"), "1" => row("k", "b")}
    assert doc["more"] == %{"0" => row("k", "m")}
  end

  test "a nested list is read against its own parent row, moved or not" do
    form = %{
      "sections" => [
        %{"_key" => "a", "items" => [row("i", "a1"), row("i", "a2")]},
        %{"_key" => "b", "items" => [row("i", "b1")]}
      ]
    }

    params = %{
      "doc" => %{
        "sections" => %{
          "0" => %{"_key" => "b", "items" => %{"0" => row("i", "b1"), "1" => row("i", "b2")}},
          "1" => %{"_key" => "a", "items" => %{"0" => row("i", "a1"), "1" => row("i", "a2")}}
        }
      }
    }

    sections = KeyOnce.only_once(params, form)["doc"]["sections"]
    assert sections["0"]["items"] == %{"0" => row("i", "b1")}
    assert sections["1"]["items"] == %{"0" => row("i", "a1"), "1" => row("i", "a2")}
  end

  test "LiveView's _unused_ keys do not hide a repeated key" do
    form = %{"rows" => [row("k", "a")]}

    params = %{
      "doc" => %{
        "rows" => %{"0" => row("k", "first"), "1" => row("k", "second"), "_unused_0" => ""}
      }
    }

    assert KeyOnce.only_once(params, form)["doc"]["rows"] == %{
             "0" => row("k", "first"),
             "_unused_0" => ""
           }
  end

  test "two kept rows with one stored row's _json are stored once" do
    stored = row("k", "a")
    json = %{"_json" => Jason.encode!(stored)}
    form = %{"tags" => ["x", stored]}
    params = %{"doc" => %{"tags" => %{"0" => "x", "1" => json, "2" => json}}}

    assert KeyOnce.only_once(params, form)["doc"]["tags"] == %{"0" => "x", "1" => json}
  end

  test "a _json row the buffer holds twice is kept twice" do
    stored = row("k", "a")
    json = %{"_json" => Jason.encode!(stored)}
    form = %{"tags" => [stored, stored]}
    params = %{"doc" => %{"tags" => [json, json, json]}}

    assert KeyOnce.only_once(params, form)["doc"]["tags"] == [json, json]
  end

  test "a new keyed parent at an existing index does not inherit the old parent's shared children" do
    form = %{
      "sections" => [
        %{"_key" => "a", "items" => [row("i", "a1"), row("i", "a2")]}
      ]
    }

    params = %{
      "doc" => %{
        "sections" => %{
          "0" => %{"_key" => "b", "items" => %{"0" => row("i", "b1"), "1" => row("i", "b2")}}
        }
      }
    }

    sections = KeyOnce.only_once(params, form)["doc"]["sections"]
    assert sections["0"]["items"] == %{"0" => row("i", "b1")}
  end

  test "params with no doc pass through" do
    assert KeyOnce.only_once(%{"_target" => ["x"]}, %{}) == %{"_target" => ["x"]}
  end
end

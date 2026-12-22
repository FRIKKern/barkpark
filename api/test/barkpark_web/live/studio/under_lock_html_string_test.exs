defmodule BarkparkWeb.Studio.UnderLockHtmlStringTest do
  @moduledoc """
  task-17e71e1567aa0ab3: whether A is held (the banner, A's words in the view)
  when another editor wrote the text of an object or a row under A's save, and
  a stored HTML string is on one side of it. Words A typed are held; a text A
  left alone is not: the hold put A's old text over the other editor's.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.PortableText
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.UnderLock

  @old "<p>Old\r\ntext</p>"
  @boxed "<p>Oldtext</p>"
  @image ~s(<p>Hello</p><img src="/x.png">)
  @table "<table><tr><td>Hello</td></tr></table>"

  @story %{"name" => "story", "type" => "richText"}
  @object %{"name" => "object", "type" => "composite", "fields" => [@story]}
  @rows %{"name" => "rows", "type" => "arrayOf", "of" => Map.delete(@object, "name")}

  defp blocks(html), do: PortableText.from_html(html)

  # `was` is what A's page showed, `theirs` what the store held under A's save.
  defp held?(was, posted, theirs, now \\ :theirs) do
    now = if now == :theirs, do: theirs, else: now

    results =
      for {name, path, put} <- [
            {"doc[object].story", ["object", "story"], &%{"object" => %{"story" => &1}}},
            {"doc[rows][0].story", ["rows", 0, "story"],
             &%{"rows" => [%{"_key" => "a", "story" => &1}]}}
          ] do
        saved = %Phoenix.LiveView.Socket{
          assigns: %{
            __changed__: %{},
            editor_schema: %{fields: [@object, @rows]},
            editor_doc: %{content: put.(now), saved_over: put.(theirs)},
            editor_form: put.(theirs)
          }
        }

        post = put.(posted)
        {_, acts} = UnderLock.acts(saved, [], %{name => {path, was, nil}}, {post, post})
        Enum.map(acts, &elem(&1, 0))
      end

    assert [act, act] = results
    assert act in [[], [:held]]
    act == [:held]
  end

  test "a string A left alone, over what another editor wrote: not held" do
    for theirs <- [@table, blocks("<p>B</p>")], posted <- [@old, @boxed] do
      refute held?(@old, posted, theirs), inspect({posted, theirs})
    end
  end

  test "a string A edited, over another editor's table: held" do
    assert held?(@old, "<p>Old text, A</p>", @table)
    assert held?(@image, "<p>Hello</p>", @table)
  end

  test "blocks or an empty text over another editor's string: held when A typed" do
    refute held?(blocks("<p>Hello</p>"), "<p>Hello</p>", @table)
    assert held?(blocks("<p>Hello</p>"), "<p>Hello, A</p>", @table)
    assert held?(blocks("<p>Hello</p>"), "<p>Hello, A</p>", @image)

    for was <- [nil, [], :unknown], theirs <- [@table, ~s(<img src="/x.png">)] do
      assert held?(was, "<p>A</p>", theirs), inspect({was, theirs})
    end
  end

  test "no one else wrote it: not held" do
    refute held?(@old, "<p>A</p>", @old, blocks("<p>A</p>"))
    refute held?(nil, "<p>A</p>", "", blocks("<p>A</p>"))
  end
end

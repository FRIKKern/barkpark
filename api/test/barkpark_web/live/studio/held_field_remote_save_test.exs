defmodule BarkparkWeb.Studio.HeldFieldRemoteSaveTest.Halt do
  @moduledoc false
  # Refuses every write while the flag is on ("Save cancelled").
  def lifecycle_hooks, do: %{before_save: [&__MODULE__.halt/1]}

  def halt(_doc),
    do: if(:persistent_term.get(__MODULE__, false), do: {:halt, "held"}, else: :ok)
end

defmodule BarkparkWeb.Studio.HeldFieldRemoteSaveTest do
  @moduledoc """
  A field held as not saved (`RefusedSave`) is not a conflict with another
  editor's save of a different field (#26162).

  B's title is refused by the store and held in B's form. A saves the note.
  B's form takes A's note, keeps the held title, and says nothing about
  another user: nothing of B's was rewritten. Before, the held title kept
  `editor_dirty` on, and every remote save after it raised the "Updated by
  another user" banner. A save that does rewrite the held field still does.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.HeldFieldRemoteSaveTest.Halt

  @dataset "production"
  @long String.duplicate("x", 300)

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "hf_post_#{n}"
    doc_id = "hf-post-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "HF posts",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "excerpt", "title" => "Excerpt", "type" => "string"},
            %{"name" => "note", "title" => "Note", "type" => "string"}
          ]
        },
        @dataset
      )

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => doc_id,
          "title" => "Fixture post",
          "content" => %{"excerpt" => "First", "note" => "N"}
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "hf-editors-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "hf-editors", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    prior = Barkpark.PluginEnv.capture()
    Barkpark.PluginEnv.put!([Halt])
    :persistent_term.put(Halt, false)

    on_exit(fn ->
      Barkpark.PluginEnv.restore(prior)
      :persistent_term.put(Halt, false)
    end)

    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"
    {:ok, conn: conn, base: base, type: type, doc_id: doc_id}
  end

  defp open(c) do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.type}/#{c.doc_id}")
    view
  end

  defp shown(view, name) do
    html = view |> element(~s(#editor-form input[name="doc[#{name}]"])) |> render()
    [_, value] = Regex.run(~r/value="([^"]*)"/, html)
    value
  end

  # The whole form as the page shows it, with one field changed.
  defp change(view, name, value) do
    form = Map.new(~w(title excerpt note), &{&1, shown(view, &1)})

    view
    |> element("#editor-form")
    |> render_change(%{"_target" => ["doc", name], "doc" => Map.put(form, name, value)})
  end

  defp stored(c) do
    {doc, _draft?, _published?} = Content.fetch_doc_with_draft(c.type, c.doc_id, @dataset)
    {doc.title, doc.content["excerpt"], doc.content["note"]}
  end

  defp banner?(view), do: has_element?(view, ~s([data-test-id="doc-conflict-banner"]))

  defp mark(view, name) do
    field = ~s|#editor-form .editor-field:has(input[name="doc[#{name}]"]) .field-errors|

    if has_element?(view, field), do: view |> element(field) |> render(), else: ""
  end

  test "a remote save of another field updates the form with no conflict banner", c do
    a = open(c)
    b = open(c)

    change(b, "title", @long)
    assert mark(b, "title") =~ "255"
    render(a)

    change(a, "note", "From A")
    html = render(b)

    assert stored(c) == {"Fixture post", "First", "From A"}
    assert shown(b, "note") == "From A"
    assert shown(b, "title") == @long
    assert mark(b, "title") =~ "255"
    refute banner?(b)
    refute html =~ "Updated by another user"

    # A second remote save is quiet too, and B's own next field still saves.
    change(a, "excerpt", "Also A")
    render(b)
    assert shown(b, "excerpt") == "Also A"
    refute banner?(b)

    change(b, "note", "From B")
    assert stored(c) == {"Fixture post", "Also A", "From B"}
    assert shown(b, "title") == @long
    refute banner?(b)
  end

  test "a remote save of the held field itself is still a conflict", c do
    a = open(c)
    b = open(c)

    change(b, "title", @long)
    render(a)

    change(a, "title", "Retitled by A")
    html = render(b)

    assert stored(c) == {"Retitled by A", "First", "N"}
    assert shown(b, "title") == @long
    assert banner?(b)
    assert html =~ "Updated by another user"
  end

  test "with a second field unsaved, a remote save that rewrote it is a conflict", c do
    a = open(c)
    b = open(c)

    change(b, "title", @long)

    # B's excerpt is typed, and the store cancels its save: unsaved too.
    :persistent_term.put(Halt, true)
    change(b, "excerpt", "Excerpt by B")
    :persistent_term.put(Halt, false)
    render(a)

    change(a, "note", "From A")
    render(b)
    assert shown(b, "note") == "From A"
    assert shown(b, "excerpt") == "Excerpt by B"
    refute banner?(b)

    change(a, "excerpt", "Excerpt by A")
    html = render(b)

    assert stored(c) == {"Fixture post", "Excerpt by A", "From A"}
    assert shown(b, "excerpt") == "Excerpt by B"
    assert shown(b, "title") == @long
    assert banner?(b)
    assert html =~ "Updated by another user"
  end
end

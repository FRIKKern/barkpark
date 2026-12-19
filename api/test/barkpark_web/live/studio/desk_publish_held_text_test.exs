defmodule BarkparkWeb.Studio.DeskPublishHeldText.HaltOnFail do
  @moduledoc false
  # Refuses any save whose excerpt holds "FAIL": "Save cancelled".
  def lifecycle_hooks, do: %{before_save: [&__MODULE__.halt/1]}

  def halt(%{doc: doc}) do
    excerpt = (Map.get(doc, "content") || %{})["excerpt"]

    if is_binary(excerpt) and String.contains?(excerpt, "FAIL"),
      do: {:halt, "forced by the test"},
      else: :ok
  end

  def halt(_), do: :ok
end

defmodule BarkparkWeb.Studio.DeskPublishHeldTextTest do
  @moduledoc """
  Publish with a held field keeps the typed text in the form (#26163).

  Publish takes the stored value, and the form is drawn again from the store.
  A field the store refused (`RefusedSave`) held text the writer typed: it
  must still be in the form after the publish, still marked not saved.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy
  alias BarkparkWeb.PublishReviewTestHelpers
  alias BarkparkWeb.Studio.DeskPublishHeldText.HaltOnFail

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "dph_post_#{n}"
    doc_id = "dph-post-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "DPH posts",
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
    raw = "dph-editors-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "dph-editors", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    prior = Barkpark.PluginEnv.capture()
    Barkpark.PluginEnv.put!([HaltOnFail])
    on_exit(fn -> Barkpark.PluginEnv.restore(prior) end)

    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"
    {:ok, conn: conn, base: base, type: type, doc_id: doc_id}
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp shown(view, name) do
    html = view |> element(~s(#editor-form input[name="doc[#{name}]"])) |> render()
    [_, value] = Regex.run(~r/value="([^"]*)"/, html)
    value
  end

  defp change(view, name, value) do
    form = Map.new(~w(title excerpt note), &{&1, shown(view, &1)})

    view
    |> element("#editor-form")
    |> render_change(%{"_target" => ["doc", name], "doc" => Map.put(form, name, value)})
  end

  defp strip(html), do: html |> String.replace(~r/<[^>]+>/, "") |> String.trim()

  defp open(c) do
    {:ok, view, _html} = live(c.conn, "#{c.base}/_desk/#{c.type};#{c.doc_id}")
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)
    view
  end

  defp stored(c), do: Content.get_document(c.doc_id, c.type, @dataset)

  # The held excerpt is in the form, marked "Not saved", and the leave guard
  # names it (and only it).
  defp assert_held(view, text, reason) do
    assert shown(view, "excerpt") == text

    field = ~s|#editor-form .editor-field:has(input[name="doc[excerpt]"]) .field-errors|
    assert view |> element(field) |> render() |> strip() =~ "Not saved: " <> reason

    pane = view |> element("[data-pane-editing][data-desk-held]") |> render()
    [_, ask] = Regex.run(~r/data-desk-held="([^"]*)"/, pane)
    assert ask == "Not saved: Excerpt. What you typed there will be lost."

    assert MapSet.member?(:sys.get_state(view.pid).socket.assigns.editor_unsaved_keys, "excerpt")
  end

  test "the desk: a held excerpt is still in the form after publish, still not saved", c do
    view = open(c)

    change(view, "excerpt", "Typed FAIL")
    change(view, "note", "N2")
    assert_held(view, "Typed FAIL", "forced by the test")

    PublishReviewTestHelpers.publish(view)
    render_async(view, 5_000)

    # Publish took the stored excerpt; the form keeps what was typed.
    {:ok, published} = stored(c)
    assert published.content["excerpt"] == "First"
    assert published.content["note"] == "N2"

    assert shown(view, "note") == "N2"
    assert_held(view, "Typed FAIL", "forced by the test")
  end

  test "the desk: a held excerpt is still in the form after publish and unpublish", c do
    view = open(c)

    change(view, "excerpt", "Typed FAIL")
    PublishReviewTestHelpers.publish(view)
    render_async(view, 5_000)
    assert {:ok, _} = stored(c)
    assert_held(view, "Typed FAIL", "forced by the test")

    BarkparkWeb.EditorPost.press(view, "unpublish", %{})
    BarkparkWeb.EditorPost.press(view, "confirm-unpublish", %{})
    render_async(view, 5_000)

    # Unpublished, and the form still keeps what was typed.
    assert {:error, _} = stored(c)
    assert_held(view, "Typed FAIL", "forced by the test")
  end

  test "the desk: typing held over another editor's save is kept across publish", c do
    a = open(c)
    b = open(c)

    # B's excerpt does not land; A rewrites the same excerpt: a conflict.
    change(b, "excerpt", "Fi FAIL")
    change(a, "excerpt", "Fixed")
    render(b)
    assert has_element?(b, ~s([data-test-id="doc-conflict-banner"]))
    assert shown(b, "excerpt") == "Fi FAIL"

    PublishReviewTestHelpers.publish(b)
    render_async(b, 5_000)

    # Publish took A's stored excerpt; B's typing stays, still not saved.
    {:ok, published} = stored(c)
    assert published.content["excerpt"] == "Fixed"
    assert_held(b, "Fi FAIL", "forced by the test")
  end
end

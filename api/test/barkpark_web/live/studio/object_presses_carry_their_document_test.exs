defmodule BarkparkWeb.Studio.ObjectPressesCarryTheirDocumentTest do
  @moduledoc """
  task-368a66776be34e00 (#26772), the second part of task-176bd529276ff8b3:
  the rich-text hook's inserts and opens, the object dialog's events, a
  field canvas's ops and a schema's own action are run for the document
  they were pressed in, or not at all.

  Each ran against whatever document the socket held when it arrived. Sent
  from A and arriving after the pane had opened B, an insert or an open
  wrote A's body into B, the dialog's Save wrote into B's dialog, a field
  canvas's "Keep mine" wrote A's ops into B under B's revision, and a schema
  action opened its dialog over B. A schema action's dialog stayed open
  over B too, and its confirm ran.

  Each now names its document (`PostIdentity.pressed/3`); the mark is the
  one the page carries, read from the rendered page (`EditorPost`). The
  object dialog and the schema action's dialog close when the pane opens
  another document (`PostIdentity.leave/2`).

  Both surfaces: the desk and the old Studio page.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.{Document, PortableText}
  alias Barkpark.Plugins.Registry
  alias Barkpark.Tenancy
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  @dataset "production"
  @quote "c0ffee000002"
  @link "c0ffee0000l1"
  @ran {__MODULE__, :ran}

  # A schema action's handler: says which document it ran for.
  defmodule RecordingPlugin do
    def resolve_action_handlers(prev, _ctx) do
      Map.put(prev, "identity-stub", fn doc_id, _dataset, mode ->
        case :persistent_term.get(
               {BarkparkWeb.Studio.ObjectPressesCarryTheirDocumentTest, :ran},
               nil
             ) do
          pid when is_pid(pid) -> send(pid, {:action_ran, doc_id, mode})
          _ -> :ok
        end

        {:ok, %{}}
      end)
    end
  end

  setup %{conn: conn} do
    Application.delete_env(:barkpark, :plugins)
    Registry.reset()
    :ok = Registry.register(RecordingPlugin, %{"plugin_name" => "identity-stub-plugin"})
    :persistent_term.put(@ran, self())

    on_exit(fn ->
      :persistent_term.erase(@ran)
      Application.delete_env(:barkpark, :plugins)
      Registry.reset()
    end)

    n = System.unique_integer([:positive])
    object = "idquote#{n}"
    type = "object_identity_#{n}"
    a = "object-identity-a-#{n}"
    b = "object-identity-b-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => object,
          "kind" => "object",
          "title" => "Quote",
          "fields" => [
            %{"name" => "quote", "type" => "text"},
            %{"name" => "lines", "type" => "array", "of" => [%{"type" => "string"}]}
          ]
        },
        @dataset
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Articles",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "body",
              "title" => "Body",
              "type" => "richText",
              "blocks" => %{
                "of" => [%{"name" => object}],
                "annotations" => [%{"name" => "link"}],
                "inline" => [%{"name" => object}]
              }
            },
            %{"name" => "canvas", "title" => "Canvas", "type" => "richText", "editor" => "blocks"}
          ],
          "actions" => [
            %{
              "name" => "identity-stub",
              "label" => "Stub action",
              "kind" => "modal",
              "modal" => %{"title" => "Run it?", "steps" => ["dryrun", "real"]}
            }
          ]
        },
        @dataset
      )

    for {id, word} <- [{a, "A"}, {b, "B"}] do
      {:ok, _} =
        Content.create_document(
          type,
          %{"doc_id" => id, "title" => "Doc #{word}", "body" => body(object, word)},
          @dataset
        )

      {:ok, _} = Content.publish_document(id, type, @dataset)
    end

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "object-identity-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "object-identity", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok,
     conn: conn,
     type: type,
     object: object,
     a: a,
     b: b,
     studio: {&"#{base}/#{type}/#{&1}", "#editor-form"},
     desk: {&"#{base}/_desk/#{type};#{&1}", "[data-pane-editing] #editor-form"}}
  end

  # A paragraph with a link on its text, and a quote block.
  defp body(object, word) do
    [
      %{
        "_key" => "c0ffee000001",
        "_type" => "block",
        "style" => "normal",
        "markDefs" => [
          %{"_key" => @link, "_type" => "link", "href" => "https://example.com/#{word}"}
        ],
        "children" => [
          %{
            "_key" => "c0ffee000001s0",
            "_type" => "span",
            "text" => "Text of #{word}",
            "marks" => [@link]
          }
        ]
      },
      %{"_key" => @quote, "_type" => object, "quote" => "Said in #{word}", "lines" => ["one"]}
    ]
  end

  defp await(view, sel, id) do
    want = ~s(#{sel}[phx-value-_bp_doc*="#{id}"])
    assert Enum.any?(1..200, fn _ -> has_element?(view, want) or (Process.sleep(10) && false) end)
  end

  defp open(c, surface, id) do
    {url, sel} = Map.fetch!(c, surface)
    {:ok, view, _html} = live(c.conn, url.(id))
    render_async(view, 5_000)
    await(view, sel, id)
    {view, sel}
  end

  defp goes_to({view, sel}, c, surface, id) do
    {url, _sel} = Map.fetch!(c, surface)
    render_patch(view, url.(id))
    await(view, sel, id)
  end

  defp rows(c) do
    Barkpark.Repo.all(
      from d in Document,
        where: d.type == ^c.type and d.dataset == @dataset,
        order_by: d.doc_id,
        select: {d.doc_id, d.rev, d.content}
    )
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  defp dialog(view) do
    case assigns(view)[:object_dialog] do
      %{} = d -> Map.take(d, [:kind, :key, :value, :doc])
      other -> other
    end
  end

  # What the store and the page hold: a press that did nothing leaves it.
  defp held(c, view),
    do: {rows(c), dialog(view), assigns(view)[:confirm_modal], assigns(view).flash}

  # The body as A's editor holds it, with an edit: what the hook sends from A.
  defp html_of_a(c), do: PortableText.to_html(body(c.object, "A, edited"))

  @hook_presses ~w(pt-block-open pt-block-insert pt-def-open pt-def-insert pt-inline-open
                   pt-inline-insert)

  defp hook_params("pt-block-open", c),
    do: %{"field" => "body", "key" => @quote, "html" => html_of_a(c)}

  defp hook_params("pt-block-insert", c),
    do: %{"field" => "body", "type" => c.object, "pending" => "p1", "html" => html_of_a(c)}

  defp hook_params("pt-def-open", c),
    do: %{"field" => "body", "key" => @link, "html" => html_of_a(c)}

  defp hook_params("pt-def-insert", c),
    do: %{"field" => "body", "type" => "link", "key" => "c0ffeefresh1", "html" => html_of_a(c)}

  defp hook_params("pt-inline-open", c),
    do: %{"field" => "body", "key" => @quote, "html" => html_of_a(c)}

  defp hook_params("pt-inline-insert", c),
    do: %{"field" => "body", "type" => c.object, "key" => "c0ffeefresh2", "html" => html_of_a(c)}

  defp open_quote(view),
    do: EditorPost.press(view, "pt-block-open", %{"field" => "body", "key" => @quote})

  defp open_link(view),
    do: EditorPost.press(view, "pt-def-open", %{"field" => "body", "key" => @link})

  # Each of the dialog's events from A, and the B dialog it would land in.
  @dialog_presses ~w(object-dialog-save object-dialog-change object-dialog-array-op
                     object-dialog-remove)

  defp dialog_params("object-dialog-array-op"),
    do: %{"action" => "add_row", "path" => "doc[__object].lines", "index" => "0"}

  defp dialog_params("object-dialog-remove"), do: %{}

  defp dialog_params(_event),
    do: %{"doc[__object].quote" => "Typed in A", "_target" => ["doc[__object].quote"]}

  defp opener("object-dialog-remove"), do: &open_link/1
  defp opener(_event), do: &open_quote/1

  defp canvas_ops,
    do: [
      %{
        "op" => "append-block",
        "block" => %{"id" => "h2", "type" => "heading", "level" => 2, "text" => "From A"}
      }
    ]

  for surface <- [:desk, :studio] do
    @surface surface

    for event <- @hook_presses do
      @event event

      test "#{surface}: #{event} pushed in A that arrives after the pane opened B writes nothing",
           c do
        {view, _sel} = page = open(c, @surface, c.a)
        of_a = EditorPost.mark(view)

        goes_to(page, c, @surface, c.b)
        before = held(c, view)

        EditorPost.press(view, @event, hook_params(@event, c), of_a)
        render(view)

        assert held(c, view) == before
      end
    end

    test "#{surface}: a hook push in the open document is run for it", c do
      {view, _sel} = open(c, @surface, c.b)
      before = rows(c)

      EditorPost.press(view, "pt-block-insert", %{
        hook_params("pt-block-insert", c)
        | "html" => ""
      })

      render(view)

      refute rows(c) == before
      assert %{kind: :block} = dialog(view)
    end

    test "#{surface}: a hook push with no mark at all writes nothing and reloads the page", c do
      {view, _sel} = open(c, @surface, c.a)
      before = rows(c)

      assert {:error, {:redirect, _}} =
               render_hook(view, "pt-block-insert", hook_params("pt-block-insert", c))

      assert rows(c) == before
    end

    for event <- @dialog_presses do
      @event event

      test "#{surface}: #{event} pressed in A's dialog that lands in B's writes nothing", c do
        {view, _sel} = page = open(c, @surface, c.a)
        opener(@event).(view)
        assert %{} = dialog(view)
        of_a = EditorPost.mark(view)

        goes_to(page, c, @surface, c.b)
        opener(@event).(view)
        assert %{doc: of_b} = dialog(view)
        refute of_b == of_a["_bp_doc"]
        before = held(c, view)

        EditorPost.press(view, @event, dialog_params(@event), of_a)
        render(view)

        assert held(c, view) == before
      end
    end

    test "#{surface}: the object dialog opened in A is closed once the pane opens B", c do
      {view, _sel} = page = open(c, @surface, c.a)
      open_quote(view)
      assert %{} = dialog(view)

      goes_to(page, c, @surface, c.b)
      assert dialog(view) == nil
    end

    test "#{surface}: the dialog's own Save, with the dialog's mark, is run", c do
      {view, _sel} = open(c, @surface, c.a)
      open_quote(view)
      html = render(view)
      assert html =~ ~r/<form[^>]*id="bp-object-dialog-form-#{@quote}"[^>]*phx-value-_bp_doc=/
      before = rows(c)

      view
      |> form("#bp-object-dialog-form-#{@quote}", %{"doc[__object].quote" => "Saved in A"})
      |> render_change(%{"_target" => ["doc[__object].quote"]})

      view |> form("#bp-object-dialog-form-#{@quote}") |> render_submit()

      refute rows(c) == before
      assert dialog(view) == nil
    end

    test "#{surface}: field-block-ops from A, resent with what B answered, writes nothing", c do
      {view, _sel} = page = open(c, @surface, c.a)
      of_a = EditorPost.mark(view)
      rev_a = assigns(view).editor_doc.rev

      goes_to(page, c, @surface, c.b)
      before = rows(c)

      push = fn rev ->
        render_hook(
          view,
          "field-block-ops",
          Map.merge(of_a, %{
            "field" => "canvas",
            "request_id" => "r-#{rev}",
            "if_rev" => rev,
            "ops" => canvas_ops()
          })
        )

        # Refused before any revision is read: neither B's nor a new one.
        assert_reply(view, %{saved: false} = reply)
        refute Map.has_key?(reply, :current_rev)
        refute Map.has_key?(reply, :rev)
        reply
      end

      reply = push.(rev_a)
      # "Keep mine" sends the same ops again under the revision the answer named.
      push.(reply[:current_rev] || rev_a)

      assert rows(c) == before
    end

    test "#{surface}: field-block-ops in the open document is run for it", c do
      {view, _sel} = open(c, @surface, c.b)
      before = rows(c)

      render_hook(
        view,
        "field-block-ops",
        Map.merge(EditorPost.mark(view), %{
          "field" => "canvas",
          "request_id" => "r-b",
          "if_rev" => assigns(view).editor_doc.rev,
          "ops" => canvas_ops()
        })
      )

      assert_reply(view, %{saved: true})
      refute rows(c) == before
    end

    test "#{surface}: schema_action pressed in A that arrives after the pane opened B opens nothing",
         c do
      {view, _sel} = page = open(c, @surface, c.a)
      of_a = EditorPost.mark(view)

      goes_to(page, c, @surface, c.b)
      before = held(c, view)

      EditorPost.press(view, "schema_action", %{"name" => "identity-stub"}, of_a)
      render(view)

      assert held(c, view) == before
    end

    for step <- ~w(confirm-modal-dryrun confirm-modal-real) do
      @step step

      test "#{surface}: #{step} of a dialog no longer open runs nothing", c do
        {view, _sel} = page = open(c, @surface, c.a)
        EditorPost.press(view, "schema_action", %{"name" => "identity-stub"})
        assert %{} = assigns(view).confirm_modal

        goes_to(page, c, @surface, c.b)
        assert assigns(view).confirm_modal == nil

        # The press reaches the page that shows B: its mark is B's.
        EditorPost.press(view, @step)
        render(view)

        refute_received {:action_ran, _, _}
      end

      test "#{surface}: #{step} pressed in A's dialog that lands in B's runs nothing", c do
        {view, _sel} = page = open(c, @surface, c.a)
        of_a = EditorPost.mark(view)
        EditorPost.press(view, "schema_action", %{"name" => "identity-stub"})

        goes_to(page, c, @surface, c.b)
        EditorPost.press(view, "schema_action", %{"name" => "identity-stub"})
        before = held(c, view)

        EditorPost.press(view, @step, %{}, of_a)
        render(view)

        refute_received {:action_ran, _, _}
        assert held(c, view) == before
      end
    end

    test "#{surface}: the schema action's steps in the open document run for it", c do
      {view, _sel} = open(c, @surface, c.b)
      EditorPost.press(view, "schema_action", %{"name" => "identity-stub"})
      EditorPost.press(view, "confirm-modal-dryrun")
      assert_received {:action_ran, b_id, :dryrun}
      EditorPost.press(view, "confirm-modal-real")
      assert_received {:action_ran, ^b_id, :real}
      assert Content.published_id(b_id) == c.b
    end
  end

  test "the object dialog carries the mark of the document it was opened in", c do
    {view, _sel} = open(c, :studio, c.a)
    open_quote(view)
    assert dialog(view).doc == PostIdentity.value(@dataset, c.type, c.a)
  end
end

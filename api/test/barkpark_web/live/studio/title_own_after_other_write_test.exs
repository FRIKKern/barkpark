defmodule BarkparkWeb.Studio.TitleOwnAfterOtherWrite.Refuse do
  @moduledoc false
  # A before_save hook that refuses every write while the test says so: a
  # real `{:error, {:halted, _}}` from the writer, so the editor's save
  # answers "Save cancelled".
  @key {__MODULE__, :on}

  def on!, do: :persistent_term.put(@key, true)
  def off!, do: :persistent_term.put(@key, false)

  def lifecycle_hooks, do: %{before_save: [&__MODULE__.halt/1]}

  def halt(_),
    do: if(:persistent_term.get(@key, false), do: {:halt, "forced by the test"}, else: :ok)
end

defmodule BarkparkWeb.Studio.TitleOwnAfterOtherWriteTest do
  @moduledoc """
  task-74fe5f8efdeb850f (#26991). A refused title save leaves the typed
  title in the form (`Fields.keep_unsaved_values`). A later write of
  another path of this socket (an array op, a tree pick, a form save)
  writes that title, but only the field autosave told `RemoteValues` the
  page's own value (`settle/5`). The field's `:own` entry stayed at the
  older title, and the next title post was merged from it: a word the
  person deleted came back.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.TitleOwnAfterOtherWrite.Refuse

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "to_post_#{n}"
    doc_id = "to-post-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "TO posts",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "tags",
              "title" => "Tags",
              "type" => "arrayOf",
              "of" => %{"type" => "string"}
            }
          ]
        },
        @dataset
      )

    {:ok, _} =
      Content.create_document(
        type,
        %{"doc_id" => doc_id, "title" => "Fixture post", "content" => %{"tags" => ["a"]}},
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "to-editors-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "to-editors", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    prior = Barkpark.PluginEnv.capture()
    Barkpark.PluginEnv.put!([Refuse])
    Refuse.off!()

    on_exit(fn ->
      Refuse.off!()
      Barkpark.PluginEnv.restore(prior)
    end)

    url = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/#{type}/#{doc_id}"
    {:ok, conn: conn, url: url, type: type, doc_id: doc_id}
  end

  defp open(c) do
    {:ok, view, _html} = live(c.conn, c.url)
    view
  end

  # A title post as the page sends it: numbered (`_bp_seen`, `v` 2), the
  # number of the last value the field showed, when it has one.
  defp post_title(view, title, seq) do
    seen =
      if seq,
        do: Jason.encode!(%{"v" => 2, "doc[title]" => seq}),
        else: Jason.encode!(%{"v" => 2})

    EditorPost.change(view, %{
      "_target" => ["doc", "title"],
      "doc" => %{"title" => title},
      "_bp_seen" => seen
    })
  end

  # The number of the latest value the server holds for the title: what the
  # page reports after it showed the field's last value.
  defp last_seq(view) do
    case :sys.get_state(view.pid).socket.assigns[:editor_remote_history] do
      {_key, %{"title" => entries}} -> entries |> Enum.map(&elem(&1, 0)) |> Enum.max()
      _ -> nil
    end
  end

  defp stored_title(c) do
    {doc, _draft?, _published?} = Content.fetch_doc_with_draft(c.type, c.doc_id, @dataset)
    doc.title
  end

  for numbered? <- [true, false] do
    @numbered numbered?

    test "refused title, array op writes it, a deleted word stays deleted (numbered: #{numbered?})",
         c do
      a = open(c)
      b = open(c)

      # A's title lands: its `:own` is "Fixture post one".
      post_title(a, "Fixture post one", nil)
      assert stored_title(c) == "Fixture post one"

      # A types on; the store refuses the save. The text stays in A's form.
      Refuse.on!()
      post_title(a, "Fixture post one two three", last_seq(a))
      Refuse.off!()
      assert stored_title(c) == "Fixture post one"

      # A adds a tag: the array op writes the whole form, the typed title too.
      EditorPost.press(a, "array_op", %{
        "action" => "add_row",
        "field" => "tags",
        "path" => "doc[tags]"
      })

      assert stored_title(c) == "Fixture post one two three"
      render(b)

      # A deletes "two". The page shows its own written title.
      seq = if @numbered, do: last_seq(a)
      post_title(a, "Fixture post one three", seq)

      assert stored_title(c) == "Fixture post one three"
    end
  end

  test "wrote/3 leaves keyed-row string :born entries untouched while updating free-text title" do
    alias BarkparkWeb.Studio.StudioLive.Handlers.RemoteValues

    schema = %{
      fields: [
        %{
          "name" => "rows",
          "type" => "array",
          "of" => %{"type" => "object", "fields" => [%{"name" => "label", "type" => "string"}]}
        }
      ]
    }

    row_key = ["rows", {:k, "r1"}, "label"]

    before_doc = %{
      doc_id: "d1",
      title: "Old",
      content: %{"rows" => [%{"_key" => "r1", "label" => "A"}]}
    }

    after_doc = %{
      doc_id: "d1",
      title: "New",
      content: %{"rows" => [%{"_key" => "r1", "label" => "B"}]}
    }

    history = {
      {"post", "d1"},
      %{
        "title" => [{1, "Old", :own}],
        row_key => [{2, "A", :born}]
      }
    }

    before_socket = %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        editor_type: "post",
        editor_schema: schema,
        editor_doc: before_doc,
        editor_remote_history: history,
        editor_remote_seq: 2,
        save_status: "Saved"
      }
    }

    after_socket = %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        editor_type: "post",
        editor_schema: schema,
        editor_doc: after_doc,
        editor_remote_history: history,
        editor_remote_seq: 2,
        save_status: "Saved"
      }
    }

    written = %{"title" => "New", "rows" => [%{"_key" => "r1", "label" => "B"}]}
    updated = RemoteValues.wrote(after_socket, before_socket, written)
    {_id, map} = updated.assigns.editor_remote_history

    assert [{_, "New", :own}] = map["title"]
    assert [{2, "A", :born}] = map[row_key]
  end
end

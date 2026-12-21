defmodule BarkparkWeb.Studio.TreeCodelistRemoveFenceTest.Pick do
  @moduledoc false
  # B's pick, landing inside A's save: after `FreshRemove.check` read the
  # store and before A's Remove is written. Armed once with `{type, id}`.
  alias Barkpark.Content

  def lifecycle_hooks, do: %{before_save: [&__MODULE__.pick/1]}

  def pick(_payload) do
    case :persistent_term.get(__MODULE__, nil) do
      {type, id} ->
        :persistent_term.erase(__MODULE__)
        {doc, _, _} = Content.fetch_doc_with_draft(type, id, "production")
        {:ok, schema} = Content.get_schema(type, "production")
        {:ok, _, _} = Content.upsert_draft(doc, type, schema, %{"subject" => "FB1"}, "production")
        :ok

      _ ->
        :ok
    end
  end
end

defmodule BarkparkWeb.Studio.TreeCodelistRemoveFenceTest do
  @moduledoc """
  task-5e1d9392f218d146 (#33606): `FreshRemove.check` reads the store, then
  the Remove is saved. A pick that lands in between was erased: the save
  re-read the row and unset B's new code. The Remove is now fenced on the
  row the check read; when that row moved, nothing is written and B's code
  stays.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Content
  alias Barkpark.Content.Codelists
  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.StudioLive.PostIdentity
  alias BarkparkWeb.Studio.TreeCodelistRemoveFenceTest.Pick

  @dataset "production"
  @notice "Remove made no changes. Check the current code and try again."

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    list_id = "onixedit:tree-fence-#{n}"

    {:ok, _} =
      Codelists.register("onixedit", list_id, %{
        issue: "1",
        name: "Tree fence",
        values: [
          %{
            code: "FB",
            translations: [%{language: "eng", label: "Fiction"}],
            children:
              for(
                i <- 1..3,
                do: %{code: "FB#{i}", translations: [%{language: "eng", label: "F#{i}"}]}
              )
          }
        ]
      })

    type = "tf_book_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Tree fence",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "subject", "type" => "codelist", "codelistId" => list_id}
          ]
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "tree-fence-" <> Ecto.UUID.generate()

    {:ok, _} =
      Barkpark.Auth.create_token(
        raw,
        "tree-fence",
        @dataset,
        ~w(read write admin),
        Tenancy.get_default_workspace().id
      )

    _ = conn
    a = Plug.Test.init_test_session(Phoenix.ConnTest.build_conn(), %{"api_token" => raw})

    prior = Barkpark.PluginEnv.capture()
    Barkpark.PluginEnv.put!([Pick])

    on_exit(fn ->
      Barkpark.PluginEnv.restore(prior)
      :persistent_term.erase(Pick)
    end)

    {:ok, a: a, root: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio", type: type}
  end

  defp open(c, :desk, id) do
    {:ok, view, _} = live(c.a, "#{c.root}/_desk/#{c.type};#{id}")
    render_async(view, 5_000)
    assert has_element?(view, "[data-pane-editing] #editor-form")
    view
  end

  defp open(c, :studio, id) do
    {:ok, view, _} = live(c.a, "#{c.root}/#{c.type}/#{id}")
    assert has_element?(view, "#editor-form")
    view
  end

  defp stored(c, id) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, id, @dataset)
    doc.content || %{}
  end

  for surface <- [:desk, :studio], draft? <- [false, true] do
    @surface surface
    @draft draft?

    test "#{surface} (draft: #{draft?}): B's pick between A's check and write stays", c do
      id = "tf-#{System.unique_integer([:positive])}"

      {:ok, _} =
        Content.create_document(
          c.type,
          %{"doc_id" => id, "title" => "Book", "content" => %{"subject" => "FB2"}},
          @dataset
        )

      if @draft do
        {doc, _, _} = Content.fetch_doc_with_draft(c.type, id, @dataset)
        {:ok, schema} = Content.get_schema(c.type, @dataset)
        {:ok, _, _} = Content.upsert_draft(doc, c.type, schema, %{"title" => "Draft"}, @dataset)
      end

      a = open(c, @surface, id)
      :persistent_term.put(Pick, {c.type, id})

      press = %{PostIdentity.key() => PostIdentity.value(@dataset, c.type, id)}
      send(a.pid, {:tree_codelist_pick, %{name: "doc[subject]", value: "", press: press}})
      render(a)

      assert :persistent_term.get(Pick, nil) == nil, "B's pick never landed"
      assert stored(c, id)["subject"] == "FB1"
      assert has_element?(a, ".flash-info, #dk-flash [data-kind=info]", @notice)
    end
  end
end

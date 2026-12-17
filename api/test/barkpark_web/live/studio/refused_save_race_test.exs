defmodule BarkparkWeb.Studio.RefusedSaveRace.LoseEveryRace do
  @moduledoc false
  # A before_save hook that moves the draft's rev under every write whose
  # excerpt holds "RACE", so the rev fence refuses each one with a real
  # `{:error, {:rev_mismatch, _}}`, and counts the write attempts.
  import Ecto.Query

  def lifecycle_hooks, do: %{before_save: [&__MODULE__.race/1]}

  def race(%{doc: doc, prev_doc: %Barkpark.Content.Document{id: id}}) when not is_nil(id) do
    excerpt = (Map.get(doc, "content") || %{})["excerpt"]

    if is_binary(excerpt) and String.contains?(excerpt, "RACE") do
      :counters.add(:persistent_term.get(__MODULE__), 1, 1)

      Barkpark.Repo.update_all(
        from(d in Barkpark.Content.Document, where: d.id == ^id),
        set: [rev: Ecto.UUID.generate()]
      )
    end

    :ok
  end

  def race(_), do: :ok
end

defmodule BarkparkWeb.Studio.RefusedSaveRaceTest do
  @moduledoc """
  A save that keeps losing the revision race is tried a bounded number of
  times (#26161, task-774fb62f07e31aab).

  `Forms.upsert_draft/6` retries a moved rev up to `Forms.max_attempts/0`
  times inside one write. Cutting fields out of the post cannot win a rev
  race, so `RefusedSave.write/4` holds the field instead of trying cut-down
  posts, each with its own retries (about 90 attempts before).
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.Forms
  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.RefusedSaveRace.LoseEveryRace

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "rsr_post_#{n}"
    doc_id = "rsr-post-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "RSR posts",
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
    raw = "rsr-editors-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "rsr-editors", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    counter = :counters.new(1, [])
    :persistent_term.put(LoseEveryRace, counter)

    prior = Barkpark.PluginEnv.capture()
    Barkpark.PluginEnv.put!([LoseEveryRace])

    on_exit(fn ->
      Barkpark.PluginEnv.restore(prior)
      :persistent_term.erase(LoseEveryRace)
    end)

    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"
    {:ok, conn: conn, base: base, type: type, doc_id: doc_id, counter: counter}
  end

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
  defp status(view), do: view |> element("#editor-form .save-status") |> render() |> strip()

  test "one autosave that loses every rev race makes at most Forms.max_attempts/0 attempts",
       c do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.type}/#{c.doc_id}")

    # A draft first, so the next write is fenced on its rev.
    change(view, "note", "N2")
    assert :counters.get(c.counter, 1) == 0

    change(view, "excerpt", "RACE")
    attempts = :counters.get(c.counter, 1)

    assert attempts > 1, "a lost race is retried, got #{attempts} attempt(s)"

    assert attempts <= Forms.max_attempts(),
           "one autosave made #{attempts} write attempts; the cap is #{Forms.max_attempts()}"

    # Exhausted: the field is held with the reason, its value kept.
    assert status(view) == "Not saved: Excerpt"
    assert shown(view, "excerpt") == "RACE"
  end

  test "with a field held, the cut-down posts stop at the first lost race", c do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.type}/#{c.doc_id}")

    change(view, "note", "N2")
    change(view, "title", String.duplicate("x", 300))
    assert status(view) == "Not saved: Title"
    assert :counters.get(c.counter, 1) == 0

    # The whole post is refused for the held title (1 attempt); the first
    # cut-down post loses the race through its retries; no second one.
    change(view, "excerpt", "RACE")
    attempts = :counters.get(c.counter, 1)
    cap = 1 + Forms.max_attempts()

    assert attempts <= cap, "one autosave made #{attempts} write attempts; the cap is #{cap}"

    assert status(view) == "Not saved: Excerpt, Title"
    assert shown(view, "excerpt") == "RACE"
  end
end

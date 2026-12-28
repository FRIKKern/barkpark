defmodule BarkparkCloud.Sites.FormsEndpointTest do
  @moduledoc """
  Turning a site's forms on and off against a box that keeps the publish rule
  (`FormsBox`): what is sent, what is live afterwards, and whose work survives.

  The box's row is stored and owns its url host: `Registry.reveal_admin_token/1`
  gives the admin token to no other row.
  """
  use BarkparkCloud.DataCase, async: true

  alias BarkparkCloud.{Accounts, FormsBox, Registry, UrlClaimFixtures}
  alias BarkparkCloud.Registry.{Barkpark, Site, Vault}
  alias BarkparkCloud.Sites.Forms

  @id "form-endpoint-blog"
  @box_url "https://acme.barkpark.cloud"

  setup do
    n = System.unique_integer([:positive])
    {:ok, team} = Accounts.create_team(%{name: "Team #{n}", slug: "team-#{n}"})
    {:ok, bp} = Registry.register_barkpark(team, %{name: "BP #{n}", slug: "bp-#{n}"})

    bp
    |> Ecto.Changeset.change(
      url: @box_url,
      admin_token_encrypted: Vault.encrypt("instance-admin-token")
    )
    |> Repo.update!()
    |> UrlClaimFixtures.claim_url_host!()

    :ok
  end

  defp site(attrs \\ %{}) do
    Map.merge(
      %Site{
        slug: "blog",
        domains: [],
        bootstrap_workspace: "acme",
        bootstrap_project: "blog",
        bootstrap_dataset: "production"
      },
      attrs
    )
  end

  defp bp, do: Repo.get_by!(Barkpark, url: @box_url)

  defp content(attrs \\ %{}) do
    Map.merge(
      %{
        "site" => "blog",
        "enabled" => true,
        "allowed_origins" => ["https://acme.barkpark.cloud"],
        "fields" => Forms.default_fields()
      },
      attrs
    )
  end

  defp off, do: content(%{"enabled" => false})

  test "the first time, the document is created and published in one request" do
    box = FormsBox.start(ids: [@id])

    assert {:ok, %{enabled: true, present: true}} = Forms.put_endpoint(site(), bp(), true)
    assert FormsBox.writes(box) == [["create", "publish"]]
    assert FormsBox.live(box, @id) == content()
    assert FormsBox.draft(box, @id) == nil
  end

  test "off takes a review: nothing is off before the yes, and it is off after" do
    was =
      content(%{
        "allowed_origins" => ["https://acme.barkpark.cloud", "https://old.example"],
        "fields" => ["name", "phone"],
        "note" => "ours"
      })

    box = FormsBox.start(live: %{@id => was})

    assert {:review, shown} = Forms.put_endpoint(site(), bp(), false)
    assert FormsBox.live(box, @id) == was

    # The whole document on both sides, with what goes away and what we do not know.
    assert shown.before["content"] == was
    assert shown.result["content"] == Map.put(off(), "note", "ours")
    assert is_binary(shown.draft_revision)

    assert {:ok, %{enabled: false}} = Forms.put_endpoint(site(), bp(), false, shown.review)
    assert FormsBox.live(box, @id) == Map.put(off(), "note", "ours")
    assert FormsBox.draft(box, @id) == nil
  end

  test "a no removes the draft the review saved, and only that one" do
    box = FormsBox.start(live: %{@id => content()})
    {:review, %{draft_revision: revision}} = Forms.put_endpoint(site(), bp(), false)

    assert Forms.discard_draft(site(), bp(), "another") == {:ok, false}
    assert FormsBox.draft(box, @id) == off()

    assert Forms.discard_draft(site(), bp(), revision) == {:ok, true}
    assert FormsBox.draft(box, @id) == nil
    assert FormsBox.live(box, @id) == content()
    # Gone already: nothing is left to tell about.
    assert Forms.discard_draft(site(), bp(), revision) == {:ok, true}
  end

  test "a no leaves the draft when somebody has changed it since" do
    box = FormsBox.start(live: %{@id => content()})
    {:review, %{draft_revision: revision}} = Forms.put_endpoint(site(), bp(), false)
    FormsBox.put(box, :drafts, @id, content(%{"note" => "theirs"}))

    assert Forms.discard_draft(site(), bp(), revision) == {:ok, false}
    assert FormsBox.draft(box, @id)["note"] == "theirs"
  end

  test "after a dialog that was only closed, the same change goes straight to the review" do
    box = FormsBox.start(live: %{@id => content()})
    {:review, _} = Forms.put_endpoint(site(), bp(), false)
    before = FormsBox.writes(box)

    assert {:review, again} = Forms.put_endpoint(site(), bp(), false)
    assert FormsBox.writes(box) == before
    # It was there before this call, so a no must not remove it.
    assert again.draft_revision == nil
    assert {:ok, %{enabled: false}} = Forms.put_endpoint(site(), bp(), false, again.review)
  end

  test "a draft with other content is never written over" do
    theirs = content(%{"fields" => ["name", "company"]})

    for live <- [%{@id => content()}, %{}] do
      box = FormsBox.start(live: live, drafts: %{@id => theirs})

      assert Forms.put_endpoint(site(), bp(), false) == {:error, :unpublished_changes}
      assert FormsBox.draft(box, @id) == theirs
      assert FormsBox.live(box, @id) == live[@id]
      assert FormsBox.writes(box) == []
    end
  end

  test "a draft that turns up while we save ours is not written over either" do
    theirs = content(%{"note" => "theirs"})
    # The first write is the one the box refuses with 428, the second saves our draft.
    arrive = &put_in(&1, [:drafts, @id], %{title: "T", content: theirs, rev: "theirs"})
    box = FormsBox.start(live: %{@id => content()}, race: {2, arrive})

    assert Forms.put_endpoint(site(), bp(), false) == {:error, :unpublished_changes}
    assert FormsBox.draft(box, @id) == theirs
    assert FormsBox.live(box, @id) == content()
  end

  test "a publication that comes while we save our draft is never offered to be taken back" do
    theirs = content(%{"note" => "theirs"})
    arrive = &put_in(&1, [:live, @id], %{title: "T", content: theirs, rev: "theirs"})
    box = FormsBox.start(live: %{@id => content()}, race: {2, arrive})

    assert Forms.put_endpoint(site(), bp(), false) == {:error, :publish_review_stale}
    assert FormsBox.live(box, @id) == theirs
    assert FormsBox.draft(box, @id) == nil

    # The next try starts from what they published.
    assert {:review, %{result: result}} = Forms.put_endpoint(site(), bp(), false)
    assert result["content"] == Map.put(off(), "note", "theirs")
  end

  test "a box that gives no review keeps no draft of ours, or we say that one is left" do
    box = FormsBox.start(live: %{@id => content()}, review_refusal: 403)
    assert Forms.put_endpoint(site(), bp(), false) == {:error, {:instance, 403}}
    assert FormsBox.draft(box, @id) == nil

    # Somebody edits the draft before we remove it (the third write).
    theirs = content(%{"note" => "theirs"})
    arrive = &put_in(&1, [:drafts, @id], %{title: "T", content: theirs, rev: "theirs"})

    box =
      FormsBox.start(live: %{@id => content()}, review_refusal: 403, race: {3, arrive})

    assert Forms.put_endpoint(site(), bp(), false) == {:error, :draft_left}
    assert FormsBox.draft(box, @id) == theirs

    # It was there before we came.
    box =
      FormsBox.start(live: %{@id => content()}, drafts: %{@id => off()}, review_refusal: 403)

    assert Forms.put_endpoint(site(), bp(), false) == {:error, :draft_left}
    assert FormsBox.draft(box, @id) == off()
  end

  test "a draft that was saved without an answer is told about" do
    for lost <- [2, {2, 502}] do
      box = FormsBox.start(live: %{@id => content()}, lost_answer: lost)

      assert Forms.put_endpoint(site(), bp(), false) == {:error, :draft_left}
      assert FormsBox.draft(box, @id) == off()
      assert FormsBox.live(box, @id) == content()
    end
  end

  test "a yes after somebody has published the same change says that it is made" do
    box = FormsBox.start(live: %{@id => content()})

    {:review, %{review: review, draft_revision: revision}} =
      Forms.put_endpoint(site(), bp(), false)

    {:ok, true} = Forms.discard_draft(site(), bp(), revision)
    FormsBox.put(box, :live, @id, off())

    assert {:ok, %{enabled: false}} = Forms.put_endpoint(site(), bp(), false, review)
    assert FormsBox.live(box, @id) == off()
  end

  test "a change between the review and the yes publishes nothing" do
    for where <- [:live, :drafts] do
      box = FormsBox.start(live: %{@id => content()})
      {:review, %{review: review}} = Forms.put_endpoint(site(), bp(), false)
      FormsBox.put(box, where, @id, content(%{"note" => "theirs"}))
      live = FormsBox.live(box, @id)

      assert Forms.put_endpoint(site(), bp(), false, review) == {:error, :publish_review_stale}
      assert FormsBox.live(box, @id) == live
    end
  end

  test "the answer tells what was published, not what the request said" do
    FormsBox.start(live: %{@id => off()})
    {:review, %{review: turns_on}} = Forms.put_endpoint(site(), bp(), true)

    assert {:ok, %{enabled: true}} = Forms.put_endpoint(site(), bp(), false, turns_on)
  end

  test "a review of another site's form publishes neither" do
    other = "form-endpoint-shop"
    theirs = content(%{"site" => "shop"})
    box = FormsBox.start(live: %{@id => content(), other => theirs})
    {:review, %{review: theirs_off}} = Forms.put_endpoint(site(%{slug: "shop"}), bp(), false)
    {:review, _} = Forms.put_endpoint(site(), bp(), false)

    assert Forms.put_endpoint(site(), bp(), false, theirs_off) == {:error, :publish_review_stale}
    assert FormsBox.live(box, @id) == content()
    assert FormsBox.live(box, other) == theirs
  end

  test "nothing is written when the box already says it, in any order" do
    now = content(%{"fields" => Enum.reverse(Forms.default_fields())})

    for {live, drafts} <- [
          {%{@id => now}, %{}},
          {%{@id => now}, %{@id => content(%{"note" => "theirs"})}},
          # A lone draft is what the intake reads.
          {%{}, %{@id => now}}
        ] do
      box = FormsBox.start(live: live, drafts: drafts)
      assert {:ok, %{enabled: true}} = Forms.put_endpoint(site(), bp(), true)
      assert FormsBox.writes(box) == []
    end
  end

  test "a box from before the review rule works as before" do
    box = FormsBox.start(live: %{@id => content()}, review: false)

    assert {:ok, %{enabled: false}} = Forms.put_endpoint(site(), bp(), false)
    assert FormsBox.live(box, @id) == off()
    assert FormsBox.writes(box) == [["createOrReplace", "publish"]]
  end

  test "a published change that cannot be read back is not reported as done or as undone" do
    FormsBox.start(live: %{@id => content()}, read_fault_after_publish: true)
    {:review, %{review: review}} = Forms.put_endpoint(site(), bp(), false)

    assert Forms.put_endpoint(site(), bp(), false, review) == {:error, :publish_unconfirmed}
  end
end

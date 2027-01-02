defmodule BarkparkCloud.Workers.AutoupdateRolloutStopsTest do
  @moduledoc """
  One server that does not reach the new version stops the whole rollout. The
  next server is not touched before a person has resumed it, and the person can
  read which server it was, why, and what to do.

  Every HTTP call the worker makes is programmed, so an unasked one fails the
  test, and the list of calls says which servers were touched.
  """
  # Not async: one case locks the settings table.
  use BarkparkCloud.DataCase, async: false

  alias BarkparkCloud.{Accounts, Registry, Repo}
  alias BarkparkCloud.Registry.Vault
  alias BarkparkCloud.StudioLinkFakeHttpClient, as: Http
  alias BarkparkCloud.Workers.AutoupdateRolloutWorker

  @started {:ok, %{status: 202, body: ~s({"ok":true})}}
  @no_answer {:error, :econnrefused}

  # `first` is the one the rollout takes first: it was checked longest ago.
  setup do
    %{
      first: server("first", %{update_checked_at: ~U[2026-07-01 00:00:00.000000Z]}),
      second: server("second", %{update_checked_at: ~U[2026-07-02 00:00:00.000000Z]})
    }
  end

  defp server(name, attrs) do
    n = System.unique_integer([:positive])
    {:ok, team} = Accounts.create_team(%{name: "Team #{n}", slug: "team-#{n}"})
    {:ok, bp} = Registry.register_barkpark(team, %{name: name, slug: "#{name}-#{n}"})

    bp
    |> Ecto.Changeset.change(
      Map.merge(
        %{
          host: "203.0.113.#{rem(n, 250) + 1}",
          url: "https://#{name}-#{n}.barkpark.cloud",
          admin_token_encrypted: Vault.encrypt("instance-admin-token-plaintext"),
          update_state: "behind",
          update_running_release: "v0.2.24",
          update_latest_release: "v0.3.0",
          autoupdate_enabled: true
        },
        attrs
      )
    )
    |> Repo.update!()
    |> BarkparkCloud.UrlClaimFixtures.claim_url_host!()
  end

  defp answer(state, more \\ %{}) do
    release = if state == "current", do: "v0.3.0", else: "v0.2.24"
    check = %{state: state, running_release: release, latest_release: "v0.3.0"}
    {:ok, %{status: 200, body: Jason.encode!(Map.merge(%{state: "idle", check: check}, more))}}
  end

  # What a server reports about its last run, one that ended `ago` seconds ago.
  defp failed(phase, ago \\ 60) do
    at = DateTime.utc_now() |> DateTime.add(-ago, :second) |> DateTime.to_iso8601()
    failure = %{phase: phase, source: "exit_code", exit_code: 1, tail: []}
    %{mode: "self_update", finished_at: at, failure: failure}
  end

  # One round of the worker, with these answers. Returns the servers it called.
  defp tick(answers) do
    Http.program(answers)
    assert AutoupdateRolloutWorker.perform(%Oban.Job{}) == :ok

    for request <- Http.requests() do
      [_, name] = Regex.run(~r{https://([a-z]+)-}, request.url)
      {request.method, name}
    end
  end

  # The update was asked for, and the time it has to land has passed.
  defp out_of_time(bp) do
    at = DateTime.add(DateTime.utc_now(), -21 * 60, :second)
    write(bp, autoupdate_triggered_at: at, autoupdate_asked_release: "v0.3.0")
  end

  defp write(bp, attrs), do: bp |> reload() |> Ecto.Changeset.change(attrs) |> Repo.update!()

  defp reload(bp), do: Registry.get_barkpark(bp.id)
  defp touched?(bp), do: reload(bp).autoupdate_triggered_at != nil

  defp why, do: Registry.autoupdate_halt().halted_reason

  # The rollout stands still, whatever the next rounds bring.
  defp assert_stands(second) do
    said = why()
    assert tick([@started]) == []
    assert tick([@started]) == []
    refute touched?(second)
    assert Registry.autoupdate_halted?() and why() == said
  end

  describe "the next server is not touched when the first one" do
    test "answers, and is not on the new version", %{first: first, second: second} do
      assert tick([@started]) == [{:post, "first"}]
      out_of_time(first)

      assert tick([answer("behind", failed("build")), @started]) == [{:get, "first"}]
      refute touched?(second)

      assert why() ==
               "The rollout stopped at first (#{first.slug}). It was asked to update to v0.3.0, and 20 minutes " <>
                 "later it still runs v0.2.24: the build failed. Automatic updates are now " <>
                 "paused for this server until someone resumes them there. Check the server, " <>
                 "then resume the rollout. No other server is updated before that."

      assert reload(first).autoupdate_paused
      assert_stands(second)
    end

    test "answers, is not on the new version, and says nothing of a failure", c do
      out_of_time(c.first)
      assert tick([answer("behind", %{state: "running"}), @started]) == [{:get, "first"}]
      assert why() =~ "later it still runs v0.2.24, and does not say that the update failed."

      # It may get there yet, and is then like any other.
      refute reload(c.first).autoupdate_paused or why() =~ "paused"
      assert_stands(c.second)
      Http.program([answer("current")])
      {:ok, there} = Registry.refresh_update_status(reload(c.first))
      assert there.update_state == "current" and not there.autoupdate_paused
      assert_stands(c.second)
    end

    test "says that it could not switch to the new version", c do
      out_of_time(c.first)
      assert tick([answer("behind", failed("merge")), @started]) == [{:get, "first"}]
      assert why() =~ "it could not switch to the new version"
      assert_stands(c.second)
    end

    test "does not answer", %{first: first, second: second} do
      out_of_time(first)
      assert tick([@no_answer, @started]) == [{:get, "first"}]
      refute touched?(second)

      assert why() ==
               "The rollout stopped at first (#{first.slug}). It was asked to update to v0.3.0, and " <>
                 "20 minutes later it does not answer. Check the server, then resume the " <>
                 "rollout. No other server is updated before that."

      refute reload(first).autoupdate_paused, "nobody has seen its update fail"
      assert_stands(second)
    end

    test "cannot be read", %{first: first, second: second} do
      for {answer, words} <- [
            {{:ok, %{status: 502, body: "<html>"}}, "its answer cannot be read"},
            {{:ok, %{status: 200, body: "<html>"}}, "its answer cannot be read"},
            {{:ok, %{status: 401, body: "{}"}}, "it does not accept Cloud's key"}
          ] do
        {:ok, _} = Registry.set_autoupdate_halted(false)
        out_of_time(first)
        assert tick([answer, @started]) == [{:get, "first"}]
        refute touched?(second)
        assert why() =~ "stopped at first" and why() =~ words
      end
    end

    test "does not take the request to update", %{first: first, second: second} do
      for {answer, words} <- [
            {@no_answer, "it does not answer"},
            {{:ok, %{status: 500, body: ~s({"error":{"code":"runner_start_failed"}})}},
             "HTTP 500"},
            # Not the server's own word: something in front of it answers.
            {{:ok, %{status: 503, body: "<html>"}}, "HTTP 503"}
          ] do
        {:ok, _} = Registry.set_autoupdate_halted(false)
        assert tick([answer, @started]) == [{:post, "first"}]
        refute touched?(first) or touched?(second)
        assert why() =~ "stopped at first" and why() =~ words
        assert why() =~ "asked to update to v0.3.0"
        assert_stands(second)
      end
    end

    test "has an update that somebody else started, and it does not land",
         %{first: first, second: second} do
      busy = {:ok, %{status: 409, body: ~s({"error":{"code":"already_running"}})}}
      assert tick([busy, @started]) == [{:post, "first"}]
      refute Registry.autoupdate_halted?(), "a busy server is waited for"

      out_of_time(first)
      assert tick([answer("behind"), @started]) == [{:get, "first"}]
      assert why() =~ "stopped at first"
      assert_stands(second)
    end
  end

  test "the last server stops the rollout too: the next release waits", %{
    first: first,
    second: second
  } do
    first |> Ecto.Changeset.change(update_state: "current") |> Repo.update!()
    out_of_time(second)
    assert tick([@no_answer]) == [{:get, "second"}]
    assert why() =~ "stopped at second"

    # A new release: the first one is behind again.
    first |> reload() |> Ecto.Changeset.change(update_state: "behind") |> Repo.update!()
    assert_stands(first)
  end

  test "a stop that cannot be stored: the next server waits, and the stop comes later", c do
    # The table refuses a halt, for the length of this test.
    refuse = "ALTER TABLE fleet_settings ADD CONSTRAINT no_halt CHECK (NOT autoupdate_halted)"
    Repo.query!(refuse)
    out_of_time(c.first)

    for answer <- [answer("behind"), @no_answer] do
      assert tick([answer, @started]) == [{:get, "first"}]
      refute Registry.autoupdate_halted?()
    end

    Repo.query!("ALTER TABLE fleet_settings DROP CONSTRAINT no_halt")
    assert tick([@no_answer, @started]) == [{:get, "first"}]
    assert why() =~ "stopped at first"
    assert_stands(c.second)
  end

  describe "a person resumes" do
    test "and the same server fails again: it stops again, before the next one", c do
      out_of_time(c.first)
      tick([answer("behind", failed("build"))])
      assert_stands(c.second)

      # As the console and the CLI do it: the server first, then the rollout.
      {:ok, _} = Registry.set_autoupdate(reload(c.first), %{autoupdate_paused: false})

      c.first
      |> reload()
      |> Ecto.Changeset.change(update_checked_at: ~U[2026-07-01 00:00:00.000000Z])
      |> Repo.update!()

      {:ok, _} = Registry.set_autoupdate_halted(false)
      assert why() == nil

      assert tick([@started]) == [{:post, "first"}]
      out_of_time(c.first)
      assert tick([@no_answer, @started]) == [{:get, "first"}]
      assert why() =~ "stopped at first" and why() =~ "does not answer"
      assert_stands(c.second)
    end

    test "and goes on without the server that failed", c do
      out_of_time(c.first)
      tick([answer("behind", failed("build"))])
      {:ok, _} = Registry.set_autoupdate_halted(false)
      assert tick([@started]) == [{:post, "second"}]
    end
  end

  test "a server that is only slow: it is back later, and the rollout still waits", c do
    out_of_time(c.first)
    tick([@no_answer])
    assert_stands(c.second)

    Http.program([answer("current")])
    {:ok, back} = Registry.refresh_update_status(reload(c.first))
    assert back.update_state == "current" and not back.autoupdate_paused
    assert_stands(c.second)

    {:ok, _} = Registry.set_autoupdate_halted(false)
    assert tick([@started]) == [{:post, "second"}]
  end

  test "inside the time it has, a server is waited for", c do
    assert tick([@started]) == [{:post, "first"}]
    assert tick([@no_answer, @started]) == [{:get, "first"}]
    assert tick([answer("behind"), @started]) == [{:get, "first"}]
    refute Registry.autoupdate_halted?()
    assert tick([answer("current"), @started]) == [{:get, "first"}, {:post, "second"}]
    refute touched?(c.first)
  end

  describe "a halt a person has set" do
    test "stays as it is, and resuming stops at the server that failed meanwhile", c do
      out_of_time(c.first)
      {:ok, _} = Registry.set_autoupdate_halted(true)

      for answer <- [answer("behind"), @no_answer] do
        assert tick([answer, @started]) == [{:get, "first"}]
        assert Registry.autoupdate_halted?() and why() == nil
      end

      refute reload(c.first).autoupdate_paused

      {:ok, _} = Registry.set_autoupdate_halted(false)
      assert tick([@no_answer, @started]) == [{:get, "first"}]
      assert why() =~ "stopped at first"
      assert_stands(c.second)
    end

    test "lets a server that lands meanwhile land", c do
      out_of_time(c.first)
      {:ok, _} = Registry.set_autoupdate_halted(true)
      assert tick([answer("current"), @started]) == [{:get, "first"}]
      refute touched?(c.first)
      {:ok, _} = Registry.set_autoupdate_halted(false)
      assert tick([@started]) == [{:post, "second"}]
    end

    test "and halting a rollout that has stopped keeps the reason; resuming clears it", c do
      out_of_time(c.first)
      tick([@no_answer])
      said = why()
      {:ok, _} = Registry.set_autoupdate_halted(true)
      assert why() == said
      {:ok, _} = Registry.set_autoupdate_halted(false)
      {:ok, _} = Registry.set_autoupdate_halted(true)
      assert why() == nil
    end

    test "is not replaced by a stop, also when the setting has never been stored" do
      assert Registry.stop_autoupdate("one") == :stopped
      assert Registry.stop_autoupdate("two") == :already_halted
      assert why() == "one"
      {:ok, _} = Registry.set_autoupdate_halted(false)
      assert Registry.stop_autoupdate("three") == :stopped
      assert why() == "three"
      assert Repo.aggregate(BarkparkCloud.Registry.FleetSettings, :count) == 1
    end
  end

  describe "a server that was left alone does not stop the others" do
    test "it is paused or pinned: it is never asked", c do
      for hold <- [%{autoupdate_paused: true}, %{pinned_release: "v0.2.24"}] do
        clear = %{autoupdate_paused: false, pinned_release: nil}
        {:ok, _} = Registry.set_autoupdate(reload(c.first), Map.merge(clear, hold))
        assert tick([@started]) == [{:post, "second"}]
        {:ok, _} = Registry.clear_autoupdate_triggered(reload(c.second))
      end

      refute Registry.autoupdate_halted?()
    end

    test "automatic updates are switched off on it", c do
      off = {:ok, %{status: 503, body: ~s({"error":{"code":"feature_not_configured"}})}}
      assert tick([off]) == [{:post, "first"}]
      refute Registry.autoupdate_halted?()
      assert reload(c.first).apply_arming == "unarmed"
      assert tick([@started]) == [{:post, "second"}]
    end
  end

  test "a report of an earlier failure says nothing about this run", c do
    out_of_time(c.first)
    tick([answer("behind", failed("build", 3600))])
    assert why() =~ "does not say that the update failed"
    refute reload(c.first).autoupdate_paused
  end

  test "a newer release is out when the server gets to the one it was asked for" do
    assert tick([@started]) == [{:post, "first"}]
    check = %{state: "behind", running_release: "v0.3.0", latest_release: "v0.3.1"}
    there = {:ok, %{status: 200, body: Jason.encode!(%{state: "idle", check: check})}}
    assert tick([there, @started]) == [{:get, "first"}, {:post, "second"}]
    refute Registry.autoupdate_halted?()
  end

  test "the release is withdrawn while the server is on its way: current is not there", c do
    assert tick([@started]) == [{:post, "first"}]
    # The newest release is the one it runs again, so it calls itself current.
    check = %{state: "current", running_release: "v0.2.24", latest_release: "v0.2.24"}
    withdrawn = {:ok, %{status: 200, body: Jason.encode!(%{state: "running", check: check})}}
    assert tick([withdrawn, @started]) == [{:get, "first"}]

    write(c.first, autoupdate_triggered_at: DateTime.add(DateTime.utc_now(), -21 * 60, :second))
    assert tick([withdrawn, @started]) == [{:get, "first"}]
    assert why() =~ "asked to update to v0.3.0, and 20 minutes later it still runs v0.2.24"
    assert_stands(c.second)
  end

  test "a server that is past the version it was asked for is there" do
    assert tick([@started]) == [{:post, "first"}]
    check = %{state: "behind", running_release: "v0.10.0", latest_release: "v0.10.1"}
    past = {:ok, %{status: 200, body: Jason.encode!(%{state: "idle", check: check})}}
    assert tick([past, @started]) == [{:get, "first"}, {:post, "second"}]
  end

  test "one name for both versions says nothing: the server is waited for", c do
    write(c.first, update_running_release: "v0.3.0")
    assert tick([@started]) == [{:post, "first"}]
    check = %{state: "behind", running_release: "v0.3.0", latest_release: "v0.3.0"}
    same = {:ok, %{status: 200, body: Jason.encode!(%{state: "running", check: check})}}
    assert tick([same, @started]) == [{:get, "first"}]
  end

  test "a name with control characters does not reach the terminal", c do
    c.first |> Ecto.Changeset.change(name: "a\e[2Jb") |> Repo.update!()
    out_of_time(c.first)
    tick([@no_answer])
    refute why() =~ "\e"
    assert why() =~ "stopped at a [2Jb ("
  end
end

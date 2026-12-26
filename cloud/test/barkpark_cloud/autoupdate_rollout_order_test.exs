defmodule BarkparkCloud.Workers.AutoupdateRolloutOrderTest do
  @moduledoc """
  A rollout asks one server at a time, in whatever order things happen: two rounds
  at once, a round that is cut off, a stop that cannot be stored, a person who
  halts at the same moment.

  The order is made by hand: something else happens inside the call to a server, or
  right after a read of the settings. Two cases use two real database connections.
  """
  use BarkparkCloud.DataCase, async: false

  import Ecto.Query, only: [from: 2]

  alias BarkparkCloud.{Accounts, Registry, Repo}
  alias BarkparkCloud.Registry.{FleetSettings, Vault}
  alias BarkparkCloud.StudioLinkFakeHttpClient, as: Http
  alias BarkparkCloud.TelemetryTap
  alias BarkparkCloud.Workers.AutoupdateRolloutWorker

  @started {:ok, %{status: 202, body: ~s({"ok":true})}}
  @no_answer {:error, :econnrefused}

  defmodule Door do
    @moduledoc "The fake client, where an answer may be a function: what happens meanwhile."
    def request(request) do
      case BarkparkCloud.StudioLinkFakeHttpClient.request(request) do
        meanwhile when is_function(meanwhile, 0) -> meanwhile.()
        answer -> answer
      end
    end
  end

  setup do
    before = Application.get_env(:barkpark_cloud, :studio_link_http_client)
    Application.put_env(:barkpark_cloud, :studio_link_http_client, Door)
    on_exit(fn -> Application.put_env(:barkpark_cloud, :studio_link_http_client, before) end)

    %{
      first: server("first", ~U[2026-07-01 00:00:00.000000Z]),
      second: server("second", ~U[2026-07-02 00:00:00.000000Z])
    }
  end

  defp server(name, checked_at) do
    n = System.unique_integer([:positive])
    {:ok, team} = Accounts.create_team(%{name: "Team #{n}", slug: "team-#{n}"})
    {:ok, bp} = Registry.register_barkpark(team, %{name: name, slug: "#{name}-#{n}"})

    bp
    |> Ecto.Changeset.change(
      host: "203.0.113.#{rem(n, 250) + 1}",
      url: "https://#{name}-#{n}.barkpark.cloud",
      admin_token_encrypted: Vault.encrypt("instance-admin-token-plaintext"),
      update_state: "behind",
      update_checked_at: checked_at,
      autoupdate_enabled: true
    )
    |> Repo.update!()
    |> BarkparkCloud.UrlClaimFixtures.claim_url_host!()
  end

  defp behind do
    check = %{state: "behind", running_release: "v0.2.24", latest_release: "v0.3.0"}
    {:ok, %{status: 200, body: Jason.encode!(%{state: "idle", check: check})}}
  end

  defp round!, do: assert(AutoupdateRolloutWorker.perform(%Oban.Job{}) == :ok)

  defp asked do
    for request <- Http.requests() do
      [_, name] = Regex.run(~r{https://([a-z]+)-}, request.url)
      {request.method, name}
    end
  end

  defp write(bp, attrs),
    do: bp.id |> Registry.get_barkpark() |> Ecto.Changeset.change(attrs) |> Repo.update!()

  defp asked_long_ago(bp),
    do: write(bp, autoupdate_triggered_at: DateTime.add(DateTime.utc_now(), -21 * 60, :second))

  # Runs `fun` once, right after this process has read the settings.
  defp after_reading_the_settings(fun) do
    me = self()
    id = "order-#{inspect(make_ref())}"

    TelemetryTap.attach(
      id,
      [:barkpark_cloud, :repo, :query],
      fn _event, _took, meta, _config ->
        if self() == me and meta[:source] == "fleet_settings" do
          TelemetryTap.detach(id)
          fun.()
        end
      end,
      nil
    )

    on_exit(fn -> TelemetryTap.detach(id) end)
  end

  describe "two rounds at once" do
    test "the other one stops the rollout between this one's two looks", c do
      write(c.first, autoupdate_triggered_at: DateTime.utc_now())
      Http.program([behind(), @no_answer, @started])

      after_reading_the_settings(fn ->
        asked_long_ago(c.first)
        round!()
      end)

      round!()
      assert asked() == [{:get, "first"}, {:get, "first"}]
      assert Registry.autoupdate_halted?()
    end

    test "the other one comes while this one asks the first server", c do
      Http.program([
        fn ->
          # The hourly check has just read the first one: it is no longer the oldest.
          write(c.first, update_checked_at: DateTime.utc_now())
          round!()
          @started
        end,
        behind(),
        @started
      ])

      round!()
      assert asked() == [{:post, "first"}, {:get, "first"}]
    end
  end

  test "Cloud is cut off right after the first server got the request", c do
    Http.program([fn -> exit(:cut_off) end])
    assert catch_exit(round!()) == :cut_off
    # The server is restarting when the hourly check comes.
    write(c.first, update_state: "unknown")

    Http.program([@no_answer, @started])
    round!()
    assert asked() == [{:get, "first"}]
  end

  test "the first server answers with an error, and the stop cannot be stored", c do
    Repo.query!("ALTER TABLE fleet_settings ADD CONSTRAINT no_halt CHECK (NOT autoupdate_halted)")
    Http.program([{:ok, %{status: 500, body: "{}"}}])
    round!()
    write(c.first, update_checked_at: DateTime.utc_now())
    Repo.query!("ALTER TABLE fleet_settings DROP CONSTRAINT no_halt")

    Http.program([behind(), @started])
    round!()
    assert asked() == [{:get, "first"}]
  end

  describe "the settings are one row" do
    test "a second one cannot be made" do
      {:ok, _} = Registry.set_autoupdate_halted(false)
      assert_raise Ecto.ConstraintError, fn -> Repo.insert!(%FleetSettings{}) end
    end

    test "a person halts at the moment the rollout stops: the person's halt stands" do
      for stored <- [:nothing, :running] do
        stop = fn -> Registry.stop_autoupdate("a server failed") end
        assert {stored, meanwhile(stored, stop)} == {stored, :already_halted}
      end
    end

    test "a person halts at the moment a server is picked: none is" do
      me = self()

      for stored <- [:nothing, :running] do
        start = fn -> Registry.start_autoupdate(fn -> send(me, :picked) && nil end) end
        assert meanwhile(stored, start) == {:ok, nil}
        refute_received :picked
      end
    end
  end

  test "a server is not picked while another is in flight, or while the rollout is halted", c do
    pick = fn -> Registry.get_barkpark(c.second.id) end
    write(c.first, autoupdate_triggered_at: DateTime.utc_now())
    assert Registry.start_autoupdate(pick) == {:ok, nil}

    {:ok, _} = c.first.id |> Registry.get_barkpark() |> Registry.clear_autoupdate_triggered()
    {:ok, _} = Registry.set_autoupdate_halted(true)
    assert Registry.start_autoupdate(pick) == {:ok, nil}

    {:ok, _} = Registry.set_autoupdate_halted(false)
    assert {:ok, %{autoupdate_triggered_at: %DateTime{}}} = Registry.start_autoupdate(pick)
  end

  # A person halts, and is not done storing it when `fun` runs on another
  # connection. `stored` is what the settings were. They are put back.
  defp meanwhile(stored, fun) do
    alias Ecto.Adapters.SQL.Sandbox
    me = self()

    Sandbox.unboxed_run(Repo, fn ->
      Repo.delete_all(FleetSettings)
      if stored == :running, do: Registry.set_autoupdate_halted(false)
    end)

    person =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transaction(fn ->
            {:ok, _} = Registry.set_autoupdate_halted(true)
            send(me, :halted)

            receive do
              :store -> :ok
            end
          end)
        end)
      end)

    assert_receive :halted, 5_000
    other = Task.async(fn -> Sandbox.unboxed_run(Repo, fun) end)
    early = Task.yield(other, 300)
    send(person.pid, :store)
    Task.await(person)
    {:ok, result} = early || Task.yield(other, 5_000)

    rows = Sandbox.unboxed_run(Repo, fn -> Repo.all(from(f in FleetSettings, select: f)) end)

    Sandbox.unboxed_run(Repo, fn ->
      Repo.delete_all(FleetSettings)
      Registry.set_autoupdate_halted(false)
    end)

    assert [%{autoupdate_halted: true, autoupdate_halted_reason: nil}] = rows
    result
  end
end

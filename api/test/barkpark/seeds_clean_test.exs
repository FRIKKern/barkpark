defmodule Barkpark.SeedsCleanTest do
  @moduledoc """
  The clean seed profile (`Barkpark.Seeds.run(:clean)`) — what a fresh
  `bp setup` install gets. Pins: NO demo rows (8 schemas / 27 docs /
  barkpark-dev-token), an admin token minted with read/write/admin + a
  workspace membership, one welcome paper, and seed-level idempotence (a
  second run mints nothing and never clobbers the paper — entrypoint.sh
  re-seeds on every container start).

  async: false — the seed reads BARKPARK_SEED_ADMIN_TOKEN from the process
  env and the plugin Registry / Bootstrap tail is a shared singleton.
  """

  use Barkpark.DataCase, async: false

  import ExUnit.CaptureIO

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.{Document, SchemaDefinition}
  alias Barkpark.Seeds
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "production"
  @demo_schema_names ~w(post page author category project siteSettings navigation colors)

  # Simulate a FRESH database inside the sandbox transaction: the host's test
  # DB may carry committed demo rows from a developer's
  # `MIX_ENV=test mix ecto.reset` (which seeds the demo profile). Deletions
  # roll back with the sandbox. Memberships referencing tokens go first.
  setup do
    Repo.delete_all(
      from(m in Barkpark.Tenancy.Membership, where: m.principal_type == "api_token")
    )

    Repo.delete_all(Barkpark.Auth.ApiToken)
    Repo.delete_all(Document)
    Repo.delete_all(SchemaDefinition)
    :ok
  end

  defp run_clean do
    capture_io(fn -> Seeds.run(:clean) end)
  end

  # Mirrors Seeds.Clean.admin_token_present?/1: the seed scope's workspace is
  # the fence, and list_tokens/2 hands back secret-free maps.
  defp admin_tokens do
    Barkpark.Tenancy.get_default_workspace().id
    |> Auth.list_tokens(@dataset)
    |> Enum.filter(fn t -> is_nil(t.revoked_at) and Auth.has_permission?(t, "admin") end)
  end

  # Plugins-off: asserts on what enabled plugins contribute (registry, schemas, desk nodes, manifest commands)
  @tag :requires_plugins
  test "seeds ONLY plugin schemas + welcome paper — no demo rows, no dev token" do
    output = run_clean()

    assert output =~ "Seed profile: clean (papers + media)"
    assert output =~ "Seeded welcome paper (/papers/welcome)"

    # None of the 8 demo schemas land; whatever schema rows exist came from
    # Plugins.Bootstrap (paper, mediaAsset, … per the registered plugin set).
    seeded_names =
      SchemaDefinition
      |> where([s], s.dataset == @dataset)
      |> select([s], s.name)
      |> Repo.all()

    assert seeded_names -- @demo_schema_names == seeded_names,
           "demo schemas leaked into the clean profile: #{inspect(seeded_names)}"

    assert "paper" in seeded_names

    # The welcome paper is the ONLY document.
    docs = Repo.all(Document)
    assert [%Document{doc_id: "welcome", type: "paper"} = paper] = docs
    assert is_list(get_in(paper.content, ["blocks"]))

    # The welcome code block is the first set of commands a new install shows.
    # A bare `bp doc ls` (no <type>) exits 2 — the stranger walk of 2026-09-30
    # (task-5ab7c2de5dcd0b27) hit it as the very first command typed.
    [code] = Enum.filter(paper.content["blocks"], &(&1["type"] == "code"))

    for line <- String.split(code["value"], "\n"),
        [cmd | _] = String.split(line, "#"),
        String.trim(cmd) in ["bp doc ls", "bp paper", "bp media"] do
      flunk("the welcome paper suggests `#{String.trim(cmd)}`, a usage error (exit 2)")
    end

    assert paper.title == "Welcome to Barkpark"
    # Article typography, so /papers/welcome shows off the article palette.
    assert get_in(paper.content, ["style"]) == "article"

    # No barkpark-dev-token.
    assert {:error, :unauthorized} = Auth.verify_token("barkpark-dev-token")
  end

  test "mints a generated admin token with read/write/admin + workspace membership, bannered once" do
    output = run_clean()

    assert [token] = admin_tokens()
    assert token.label == "admin (bp setup)"
    assert Enum.sort(token.permissions) == ["admin", "read", "write"]

    # Bound to the Default workspace WITH a membership row (without it,
    # ResolveWorkspace 403s every scoped route).
    refute is_nil(token.workspace_id)
    assert TenancyAuth.member?(token.id, token.workspace_id, :api_token)

    # SECRET-FREE listing: the door must never hand back token_hash (nor any
    # other secret-bearing key). Reds if list_tokens/2 goes back to Repo.all
    # over whole %ApiToken{} structs.
    refute Map.has_key?(token, :token_hash)

    assert Map.keys(token) |> Enum.sort() ==
             ~w(dataset expires_at id inserted_at kind label last_used_at name permissions revoked_at workspace_id)a

    # The generated raw token is printed ONCE in the store-it-now banner.
    assert [_pre, raw] = Regex.run(~r/(bp_admin_[A-Za-z0-9_-]{32})/, output)
    assert {:ok, verified} = Auth.verify_token(raw)
    assert verified.id == token.id
  end

  test "BARKPARK_SEED_ADMIN_TOKEN is minted as-received and never echoed" do
    raw = "bp_admin_test_from_env_abcdefghijklmnop"
    System.put_env("BARKPARK_SEED_ADMIN_TOKEN", raw)
    on_exit(fn -> System.delete_env("BARKPARK_SEED_ADMIN_TOKEN") end)

    output = run_clean()

    assert output =~ "Admin token installed from BARKPARK_SEED_ADMIN_TOKEN (not echoed)."
    refute output =~ raw

    assert {:ok, token} = Auth.verify_token(raw)
    assert Auth.has_permission?(token, "admin")
  end

  # pds-bl-owner-walk-reaches-the-mint AC#3. The banner is a COPY-PASTEABLE
  # instruction; a hardcoded http://localhost:4000 cannot work on any box not on
  # the default port (observed against a :47016 personal box) — the same defect
  # class as a vacuous green.
  #
  # WHAT THIS TEST CANNOT DO, stated so nobody reads more into it. The suite's
  # own endpoint IS on 4000: config/runtime.exs runs in EVERY env and sets
  # `http: [port: PORT || 4000]`, overriding test.exs's 4002. So in-process the
  # old literal and the derived value are the same string, and no assertion here
  # can tell them apart. The differential is run OUT of process, where PORT can
  # differ, and is recorded on the task row:
  #
  #     PORT=47016 MIX_ENV=test mix run -e \
  #       'IO.puts(Barkpark.Seeds.Clean.connect_url())'   # => http://localhost:47016
  #
  # What this DOES pin is that the banner never re-acquires a literal of its
  # own: it must print exactly what connect_url/0 returns, whatever that is.
  test "the connect line prints connect_url/0 — never a literal of its own" do
    output = run_clean()

    assert output =~ "--server #{Barkpark.Seeds.Clean.connect_url()} --token <token>"
    assert Barkpark.Seeds.Clean.connect_url() =~ ~r{\Ahttps?://[^:/]+:\d+\z}
  end

  @tag :wall_preservation
  test "a paper created after the seed's empty welcome lookup survives unchanged" do
    {output, winner} = race_welcome_seed("welcome")
    assert Content.get_paper("welcome", @dataset) == winner
    assert output =~ "Welcome paper already present — skipping."
  end

  @tag :wall_preservation
  test "a unique-index collision on the final welcome insert skips the seed" do
    # The draft check inside the transaction is the final lookup. The injected
    # insert shares its rollback, so assert the actual database conflict here.
    {output, _winner} = race_welcome_seed("drafts.welcome")
    assert_received {:welcome_conflict, "documents_doc_id_type_dataset_id_index"}
    assert output =~ "Welcome paper already present — skipping."
  end

  defp race_welcome_seed(lookup) do
    owner = self()
    ref = make_ref()

    # Query telemetry runs after the SELECT, before the caller sees its empty result.
    handler = fn
      _,
      _,
      %{source: "documents", query: "SELECT " <> _, params: params, result: {:ok, %{num_rows: 0}}},
      _ ->
        if self() == owner and lookup in params and not Process.get(ref, false) and
             (lookup == "welcome" or Repo.in_transaction?()) do
          Process.put(ref, true)
          blocks = [%{"id" => "user", "type" => "paragraph", "text" => "User-authored welcome"}]
          attrs = %{"slug" => "welcome", "dataset" => @dataset, "blocks" => blocks}
          {:ok, _} = Content.upsert_paper(attrs, bypass_wall: true)
          send(owner, {ref, Content.get_paper("welcome", @dataset)})
        end

      _,
      _,
      %{
        result:
          {:error, %Postgrex.Error{postgres: %{code: :unique_violation, constraint: constraint}}}
      },
      _ ->
        if self() == owner, do: send(owner, {:welcome_conflict, constraint})

      _, _, _, _ ->
        :ok
    end

    :ok = :telemetry.attach(ref, [:barkpark, :repo, :query], handler, nil)

    output =
      try do
        run_clean()
      after
        :telemetry.detach(ref)
        Process.delete(ref)
      end

    assert_received {^ref, %Document{} = winner}
    {output, winner}
  end

  test "second run is a no-op: mints no second token, never clobbers the paper" do
    run_clean()

    assert [token] = admin_tokens()
    paper_before = Content.get_paper("welcome", @dataset)
    rev_before = get_in(paper_before.content, ["rev"])

    output = run_clean()

    assert output =~ "Welcome paper already present — skipping."
    assert output =~ "Admin token already present — skipping token bootstrap."
    refute output =~ "bp_admin_"

    assert [^token] = admin_tokens()

    paper_after = Content.get_paper("welcome", @dataset)
    assert get_in(paper_after.content, ["rev"]) == rev_before
    assert paper_after.rev == paper_before.rev
  end

  # task-aa0e0b0a993b6435 — a DEV instance (config :dev_browser_token set, as
  # config/dev.exs does) gets that token installed by the clean profile too,
  # with the demo profile's exact grant; without the config (release, deploy
  # box, test env) nothing is minted — the test above pins that half.
  describe "the dev Studio browser token" do
    setup do
      prev = Application.get_env(:barkpark, :dev_browser_token)
      Application.put_env(:barkpark, :dev_browser_token, "r2d-dev-browser-token")

      on_exit(fn ->
        if prev,
          do: Application.put_env(:barkpark, :dev_browser_token, prev),
          else: Application.delete_env(:barkpark, :dev_browser_token)
      end)

      :ok
    end

    test "is installed with read/write/admin and a workspace membership, idempotently" do
      run_clean()

      assert {:ok, token} = Auth.verify_token("r2d-dev-browser-token")
      assert Enum.sort(token.permissions) == ["admin", "read", "write"]
      ws_id = Barkpark.Tenancy.get_default_workspace().id
      assert token.workspace_id == ws_id
      assert TenancyAuth.member?(token, ws_id)

      # A re-seed mints nothing new (the token row is found, not duplicated).
      count = Repo.aggregate(Barkpark.Auth.ApiToken, :count)
      run_clean()
      assert Repo.aggregate(Barkpark.Auth.ApiToken, :count) == count
    end

    test "backfills an existing dev token's workspace and seat" do
      raw = Application.fetch_env!(:barkpark, :dev_browser_token)

      assert {:ok, %{id: id, workspace_id: nil}} =
               Auth.create_token(raw, "dev-studio", "production", ["read", "write", "admin"])

      run_clean()

      ws_id = Barkpark.Tenancy.get_default_workspace().id
      assert {:ok, %{id: ^id, workspace_id: ^ws_id} = token} = Auth.verify_token(raw)
      assert TenancyAuth.member?(token, ws_id)
    end
  end
end

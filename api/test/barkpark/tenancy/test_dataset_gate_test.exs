defmodule Barkpark.Tenancy.TestDatasetGateTest do
  use Barkpark.DataCase, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.Auth.ApiToken
  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.{Dataset, TestDatasetGate}

  @actions [:write, :publish, :propose, :approve, :delete, nil, "publish"]
  @other_actors [
    :chathost,
    :claude_session,
    "bpcs_example",
    :cli,
    :bp_login,
    :api_token,
    :admin,
    :session,
    :session_bearer,
    :g_approver,
    nil,
    :unknown,
    "session_csrf",
    "b3_propose",
    %{"class" => "g_approver"},
    %{class: :session_csrf},
    %ApiToken{permissions: ["admin"]}
  ]
  @forbidden {:error, :test_dataset_forbidden}

  test "the database supplies false and disallows null" do
    assert [["boolean", "NO", "false"]] =
             Repo.query!("""
             SELECT data_type, is_nullable, column_default
             FROM information_schema.columns
             WHERE table_schema = current_schema() AND table_name = 'datasets'
               AND column_name = 'test_dataset'
             """).rows
  end

  test "only server provisioning can set or clear the persisted flag" do
    project = create_project!(create_workspace!())

    {:ok, normal} =
      Tenancy.create_dataset(project, %{slug: "trial", name: "Trial", test_dataset: true})

    assert Tenancy.get_dataset_by_id(normal.id).test_dataset == false
    normal |> Ecto.Changeset.change(test_dataset: true) |> Repo.update!()
    {:ok, trial} = Tenancy.get_or_create_dataset(project, "trial")
    assert trial.test_dataset

    assert Dataset.changeset(trial, %{"test_dataset" => false})
           |> Repo.update!()
           |> Map.fetch!(:test_dataset)

    assert @forbidden == TestDatasetGate.check(trial, :api_token, :write)
  end

  test "ordinary datasets leave every decision to existing permissions" do
    for actor <- [:session_csrf, :b3_propose | @other_actors], action <- @actions do
      assert :ok == TestDatasetGate.check(%Dataset{}, actor, action)
    end
  end

  test "only verified browser sessions can write and B3 can only propose" do
    assert_actions(:session_csrf, [:write, :publish, :propose])
    assert_actions(:b3_propose, [:propose])
    for actor <- @other_actors, do: assert_actions(actor, [])
  end

  test "missing or malformed dataset information does not grant access" do
    for dataset <- [nil, %{}, %{test_dataset: false}, %Dataset{test_dataset: nil}] do
      assert @forbidden == TestDatasetGate.check(dataset, :session_csrf, :write)
    end
  end

  test "G needs both the dedicated token and its bound identity, and cannot write or propose" do
    user = Barkpark.AccountsFixtures.register_user("#{Ecto.UUID.generate()}@example.com")
    raw = Ecto.UUID.generate()

    {:ok, _} =
      Barkpark.Auth.create_token(raw, "approver", "trial", ~w(read write publish), nil,
        owner_user_id: user.id
      )

    {:ok, %ApiToken{id: id, owner_user_id: uid} = token} = Barkpark.Auth.verify_token(raw)
    assert_actions(token, [])

    prior = Application.fetch_env(:barkpark, :test_dataset_g_approver)
    Application.put_env(:barkpark, :test_dataset_g_approver, %{token_id: id, user_id: uid})

    on_exit(fn ->
      case prior do
        :error -> Application.delete_env(:barkpark, :test_dataset_g_approver)
        {:ok, value} -> Application.put_env(:barkpark, :test_dataset_g_approver, value)
      end
    end)

    assert_actions(token, [:approve, :publish])

    for other <- [
          %ApiToken{id: id, owner_user_id: uid},
          %{token | id: Ecto.UUID.generate()},
          %{token | owner_user_id: Ecto.UUID.generate()},
          %{token | owner_user_id: nil},
          %{token | self_minted: true},
          %{token | kind: "ticket"},
          %{token | revoked_at: DateTime.utc_now()},
          %{id: id, owner_user_id: uid}
        ],
        do: assert_actions(other, [])
  end

  defp assert_actions(actor, allowed) do
    for action <- @actions do
      expected = if action in allowed, do: :ok, else: @forbidden
      assert TestDatasetGate.check(%Dataset{test_dataset: true}, actor, action) == expected
    end
  end
end

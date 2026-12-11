defmodule Barkpark.Plugins.PluginCoreEdgesFailClosedTest do
  @moduledoc """
  Step 2.2c reaches Tickets and Indx through the plugin registry. These pin
  what core does when the plugin is not there.

    * `Registry.verify_ticket_key/1`, the key check behind core's
      `RequireTicketKey`, fails closed: no plugin that exports it, one that
      raises, or one that answers in the wrong shape → `{:error, :unauthorized}`,
      and the plug answers 401. Only the first plugin that exports it decides,
      so a refusal never falls through to a later plugin.
    * The plugin search engines are installed per boot, beside
      `config :barkpark, :search_retrievers`: installing none drops "indx",
      and an explicit entry still wins.

  Not tagged `:requires_plugins`: it holds with every plugin off too.
  async: false — registers fake plugins in the global Registry and swaps the
  installed search engines.
  """
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias Barkpark.Plugins.Registry
  alias Barkpark.Search.Retrievers
  alias BarkparkWeb.Plugs.RequireTicketKey

  @moduletag :capture_log

  defmodule Raises do
    @moduledoc false
    def verify_ticket_key(_raw), do: raise("boom")
  end

  defmodule WrongShape do
    @moduledoc false
    def verify_ticket_key(_raw), do: :ok
  end

  defmodule NonAtomReason do
    @moduledoc false
    def verify_ticket_key(_raw), do: {:error, "paused"}
  end

  defmodule Accepts do
    @moduledoc false
    def verify_ticket_key(raw), do: {:ok, %{raw: raw}}
  end

  defmodule NoExport do
    @moduledoc false
    def owned_schema_types, do: []
  end

  defmodule FakeRetriever do
    @moduledoc false
  end

  setup do
    Registry.reset()
    on_exit(fn -> Registry.reset() end)
    :ok
  end

  defp register!(module) do
    name = "fail-closed-#{System.unique_integer([:positive])}"
    :ok = Registry.register(module, %{"plugin_name" => name})
    name
  end

  defp only(modules, ctx) do
    Barkpark.PluginEnv.with_plugins(Enum.map(modules, &register!/1), ctx)
  end

  describe "Registry.verify_ticket_key/1" do
    test "POSITIVE CONTROL: a plugin that accepts the key decides", ctx do
      only([Accepts], ctx)
      assert Registry.verify_ticket_key("bptk_x") == {:ok, %{raw: "bptk_x"}}
    end

    test "with no plugin that exports it, every key is refused", ctx do
      only([NoExport], ctx)
      assert Registry.verify_ticket_key("bptk_x") == {:error, :unauthorized}
    end

    test "a plugin that raises refuses, and a later accepting plugin is not asked", ctx do
      only([Raises, Accepts], ctx)
      assert Registry.verify_ticket_key("bptk_x") == {:error, :unauthorized}
    end

    test "an answer of the wrong shape refuses", ctx do
      only([WrongShape, Accepts], ctx)
      assert Registry.verify_ticket_key("bptk_x") == {:error, :unauthorized}
    end

    test "an error whose reason is not an atom refuses", ctx do
      only([NonAtomReason, Accepts], ctx)
      assert Registry.verify_ticket_key("bptk_x") == {:error, :unauthorized}
    end
  end

  describe "RequireTicketKey with no plugin that verifies ticket keys" do
    test "a key is a 401, halted, with nothing assigned", ctx do
      only([NoExport], ctx)

      conn =
        conn(:post, "/v1/tickets")
        |> put_req_header("authorization", "Bearer bptk_anything")
        |> RequireTicketKey.call([])

      assert conn.halted
      assert conn.status == 401
      refute Map.has_key?(conn.assigns, :ticket_key)
    end
  end

  describe "the plugin search engines" do
    setup do
      configured = Application.fetch_env(:barkpark, :search_retrievers)

      on_exit(fn ->
        # What the boot installed.
        Retrievers.install_declared(Registry.collect_search_retrievers())

        case configured do
          {:ok, value} -> Application.put_env(:barkpark, :search_retrievers, value)
          :error -> Application.delete_env(:barkpark, :search_retrievers)
        end
      end)

      Application.delete_env(:barkpark, :search_retrievers)
      :ok
    end

    test "a boot with no plugin engine has no indx engine, and reindex is :not_found" do
      Retrievers.install_declared(%{})

      refute Map.has_key?(Retrievers.registry(), "indx")
      assert Retrievers.reindex("indx", "production", []) == {:error, :not_found}
    end

    test "a plugin engine is served, and an explicit config entry wins over it" do
      Retrievers.install_declared(%{"indx" => Barkpark.Plugins.Indx.Retriever})
      assert Retrievers.registry()["indx"] == Barkpark.Plugins.Indx.Retriever

      Application.put_env(:barkpark, :search_retrievers, %{"indx" => FakeRetriever})
      assert Retrievers.registry()["indx"] == FakeRetriever
    end
  end
end

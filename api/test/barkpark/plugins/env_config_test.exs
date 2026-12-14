defmodule Barkpark.Plugins.EnvConfigTest do
  use ExUnit.Case, async: false

  alias Barkpark.Plugins.EnvConfig

  @mode "BARKPARK_PLUGINS_MODE"

  setup do
    previous = System.get_env(@mode)

    on_exit(fn ->
      if previous, do: System.put_env(@mode, previous), else: System.delete_env(@mode)
    end)

    System.delete_env(@mode)
    :ok
  end

  test "default and normal keep discovery, the kill switch and permissive whitelists" do
    for mode <- ["default", "normal"] do
      System.put_env(@mode, mode)
      assert EnvConfig.parse(nil) == :unset
      assert EnvConfig.parse("") == []
      assert EnvConfig.parse(" a, b ") == ["a", "b", "media", "indx"]
      assert EnvConfig.parse("none") == ["none", "media", "indx"]
    end
  end

  test "invalid modes stop boot even when the plugin list is absent or empty" do
    for mode <- ["excat", "", "EXACT"], raw <- [nil, "", "tasks"] do
      System.put_env(@mode, mode)

      error = assert_raise ArgumentError, fn -> EnvConfig.parse(raw) end
      assert error.message =~ "BARKPARK_PLUGINS_MODE"
      assert error.message =~ inspect(mode)
    end
  end

  describe "BARKPARK_PLUGINS_MODE=exact" do
    setup do
      System.put_env(@mode, "exact")
      :ok
    end

    test "no explicit names means no plugins, including when the list is unset" do
      for raw <- [nil, "", " , , ", "none", " none "] do
        assert EnvConfig.parse(raw) == []
      end
    end

    test "returns only the named plugins in order" do
      assert EnvConfig.parse("tasks") == ["tasks"]
      assert EnvConfig.parse(" quiz, , tasks, bulldocs ,") == ["quiz", "tasks", "bulldocs"]
      assert EnvConfig.parse("media") == ["media"]
      assert EnvConfig.parse("indx,tasks") == ["indx", "tasks"]
    end

    test "rejects the entire list and identifies unknown names" do
      for raw <- ["missing_plugin", "tasks,missing_plugin,quiz"] do
        assert_raise ArgumentError, ~r/BARKPARK_PLUGINS.*missing_plugin/, fn ->
          EnvConfig.parse(raw)
        end
      end
    end

    test "none must stand alone" do
      assert_raise ArgumentError, ~r/BARKPARK_PLUGINS.*none/, fn ->
        EnvConfig.parse("none,tasks")
      end
    end
  end

  describe "parse/1 — kill-switch semantics" do
    test "nil (env unset) -> :unset so :plugins stays unconfigured (discover-all)" do
      assert EnvConfig.parse(nil) == :unset
    end

    test "empty string -> [] (the kill switch: register nothing)" do
      assert EnvConfig.parse("") == []
    end

    test "comma list -> trimmed, blank-stripped name list (whitelist)" do
      assert EnvConfig.parse("a, b") == ["a", "b", "media", "indx"]
      assert EnvConfig.parse("bulldocs,onixedit") == ["bulldocs", "onixedit", "media", "indx"]
    end

    test "drops blank entries and trims surrounding whitespace" do
      assert EnvConfig.parse("  bulldocs ,, onixedit ,") == [
               "bulldocs",
               "onixedit",
               "media",
               "indx"
             ]
    end

    test "non-empty whitelist implicitly unions media (deduped); kill switch stays empty" do
      # The bp picker hides media as core, so emitted whitelists never name
      # it — omitting the union would silently kill the media schemas.
      assert EnvConfig.parse("bulldocs") == ["bulldocs", "media", "indx"]
      # Already listed -> no duplicate, position preserved.
      assert EnvConfig.parse("media,bulldocs") == ["media", "bulldocs", "indx"]
      # The kill switch must NOT gain media.
      assert EnvConfig.parse("") == []
      assert EnvConfig.parse(" , ") == []
    end

    test "non-empty whitelist implicitly unions indx; kill switch stays empty" do
      # Indx ran on every box before it had a manifest (step 2.2c), so a list
      # written before then never names it.
      assert EnvConfig.parse("tasks") == ["tasks", "media", "indx"]
      assert EnvConfig.parse("indx,tasks") == ["indx", "tasks", "media"]
      assert EnvConfig.parse("") == []
    end

    test "whitespace-only string collapses to the kill switch []" do
      assert EnvConfig.parse("   ") == []
      assert EnvConfig.parse(" , , ") == []
    end
  end
end

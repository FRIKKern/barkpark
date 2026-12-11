defmodule Barkpark.Plugins.EnvConfigTest do
  use ExUnit.Case, async: true

  alias Barkpark.Plugins.EnvConfig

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

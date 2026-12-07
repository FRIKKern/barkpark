defmodule BarkparkWeb.SandboxHostTest do
  @moduledoc "The sandbox host family matcher (`BarkparkWeb.SandboxHost`)."
  use ExUnit.Case, async: false
  import ExUnit.CaptureLog

  alias BarkparkWeb.SandboxHost

  @suffix "media.guerrilla.barkpark.cloud"

  test "the suffix comes from a `{label}.` template and refuses a bare TLD" do
    assert SandboxHost.suffix("{label}.media.guerrilla.barkpark.cloud") == @suffix
    assert SandboxHost.suffix("{label}.barkpark.media") == "barkpark.media"
    assert SandboxHost.suffix("{label}.Media.Example.COM.") == "media.example.com"
    assert SandboxHost.suffix("{label}.com") == nil
    assert SandboxHost.suffix("media.{label}.example.com") == nil
    assert SandboxHost.suffix("{label}.bad_label.example.com") == nil
    assert SandboxHost.suffix("{label}.media.127.0.0.1") == nil
    assert SandboxHost.suffix("{label}.127.0.0.1") == nil
    assert SandboxHost.suffix("{label}.media.10.0.0.1") == nil
    assert SandboxHost.suffix("{label}.media.::1") == nil
    assert SandboxHost.suffix("{label}.media.[::1]") == nil
    assert SandboxHost.suffix("{label}.media.0x7f000001") == nil
    assert SandboxHost.suffix("{label}.media.example.123") == nil
    assert SandboxHost.suffix("{label}.media.127.0.0.1.nip.io") == "media.127.0.0.1.nip.io"
    assert SandboxHost.suffix(nil) == nil
  end

  test "one DNS label under the suffix is a page" do
    assert SandboxHost.match("k3x9abc.media.guerrilla.barkpark.cloud", @suffix) ==
             {:page, "k3x9abc"}

    assert SandboxHost.match("K3X9ABC.Media.Guerrilla.Barkpark.Cloud.", @suffix) ==
             {:page, "k3x9abc"}

    assert SandboxHost.match("a-b.media.guerrilla.barkpark.cloud", @suffix) == {:page, "a-b"}
  end

  test "the parent and any deeper or malformed name are part of the family, never Studio" do
    assert SandboxHost.match(@suffix, @suffix) == :parent
    assert SandboxHost.match("a.b.media.guerrilla.barkpark.cloud", @suffix) == :other
    assert SandboxHost.match("-a.media.guerrilla.barkpark.cloud", @suffix) == :other
    assert SandboxHost.match("a_b.media.guerrilla.barkpark.cloud", @suffix) == :other
    assert SandboxHost.match(".media.guerrilla.barkpark.cloud", @suffix) == :other
  end

  test "Studio and look-alikes do not match" do
    assert SandboxHost.match("guerrilla.barkpark.cloud", @suffix) == :nomatch
    assert SandboxHost.match("evilmedia.guerrilla.barkpark.cloud", @suffix) == :nomatch
    assert SandboxHost.match("media.guerrilla.barkpark.cloud.evil.com", @suffix) == :nomatch
    assert SandboxHost.match("localhost", @suffix) == :nomatch
    assert SandboxHost.match(nil, @suffix) == :nomatch
    assert SandboxHost.match("anything", nil) == :nomatch
  end

  test "the configured family (test env: {label}.media.localhost)" do
    assert SandboxHost.match("abc.media.localhost") == {:page, "abc"}
    assert SandboxHost.match("localhost") == :nomatch
    assert SandboxHost.host_for("abc") == "abc.media.localhost"
    assert SandboxHost.host_for("a.b") == nil
    assert SandboxHost.origin?("https://abc.media.localhost")
    assert SandboxHost.origin?("http://abc.media.localhost:4000")
    refute SandboxHost.origin?("http://localhost:4000")
    refute SandboxHost.origin?("null")
  end

  describe "validate!/3 (the boot check)" do
    test "a template that does not parse refuses the boot" do
      for bad <- [
            "{LABEL}.media.x.com",
            "*.media.x.com",
            "{label}.com",
            "media.{label}.x.com",
            "{label}.media.127.0.0.1",
            "{label}.127.0.0.1",
            "{label}.media.10.0.0.1",
            "{label}.media.::1",
            "{label}.media.[::1]",
            "{label}.media.0x7f000001",
            "{label}.media.example.123"
          ] do
        assert_raise ArgumentError, ~r/not a host template/, fn ->
          SandboxHost.validate!(bad, "guerrilla.barkpark.cloud", [])
        end
      end
    end

    test "a family that holds the Studio host refuses the boot" do
      assert_raise ArgumentError, ~r/inside the sandbox host family/, fn ->
        SandboxHost.validate!("{label}.barkpark.cloud", "guerrilla.barkpark.cloud", [])
      end
    end

    test "nil (off) and a sound template pass; covering origins are returned" do
      assert SandboxHost.validate!(nil, "guerrilla.barkpark.cloud", ["https://x"]) == []

      origins = [
        "https://guerrilla.barkpark.cloud",
        "https://barkpark.cloud",
        "https://*.vercel.app",
        "https://*.barkpark.cloud",
        "//*.media.guerrilla.barkpark.cloud",
        "https://abc.media.guerrilla.barkpark.cloud"
      ]

      assert SandboxHost.validate!(
               "{label}.media.guerrilla.barkpark.cloud",
               "guerrilla.barkpark.cloud",
               origins
             ) == [
               "https://*.barkpark.cloud",
               "//*.media.guerrilla.barkpark.cloud",
               "https://abc.media.guerrilla.barkpark.cloud"
             ]
    end
  end

  describe "template/0 resolution" do
    setup do
      prior_env = System.get_env("BARKPARK_SANDBOX_HOST")
      prior_cfg = Application.fetch_env(:barkpark, :sandbox_host)
      prior_endpoint = Application.get_env(:barkpark, BarkparkWeb.Endpoint)

      on_exit(fn ->
        if prior_env,
          do: System.put_env("BARKPARK_SANDBOX_HOST", prior_env),
          else: System.delete_env("BARKPARK_SANDBOX_HOST")

        case prior_cfg do
          {:ok, v} -> Application.put_env(:barkpark, :sandbox_host, v)
          :error -> Application.delete_env(:barkpark, :sandbox_host)
        end

        Application.put_env(:barkpark, BarkparkWeb.Endpoint, prior_endpoint)
      end)

      :ok
    end

    defp put_endpoint_host(host) do
      endpoint = Application.get_env(:barkpark, BarkparkWeb.Endpoint, [])
      url = endpoint |> Keyword.get(:url, []) |> Keyword.put(:host, host)
      Application.put_env(:barkpark, BarkparkWeb.Endpoint, Keyword.put(endpoint, :url, url))
    end

    test "the env var wins, `off` turns it off, then config, then the endpoint host" do
      System.put_env("BARKPARK_SANDBOX_HOST", "{label}.barkpark.media")
      assert SandboxHost.template() == "{label}.barkpark.media"

      System.put_env("BARKPARK_SANDBOX_HOST", " OFF ")
      assert SandboxHost.template() == nil

      System.delete_env("BARKPARK_SANDBOX_HOST")
      Application.put_env(:barkpark, :sandbox_host, "{label}.media.example.com")
      assert SandboxHost.template() == "{label}.media.example.com"

      Application.delete_env(:barkpark, :sandbox_host)
      host = Application.get_env(:barkpark, BarkparkWeb.Endpoint)[:url][:host]

      assert SandboxHost.template() == "{label}.media." <> host or
               is_nil(SandboxHost.suffix("{label}.media." <> host))
    end

    test "boot_check! refuses an explicit template that does not parse" do
      System.put_env("BARKPARK_SANDBOX_HOST", "*.media.example.com")
      assert_raise ArgumentError, fn -> SandboxHost.boot_check!() end

      System.put_env("BARKPARK_SANDBOX_HOST", "{label}.media.127.0.0.1")
      assert_raise ArgumentError, ~r/not a host template/, fn -> SandboxHost.boot_check!() end
    end

    test "IP-literal and numeric-TLD endpoint hosts disable derived sandbox hosts and warn" do
      System.delete_env("BARKPARK_SANDBOX_HOST")
      Application.delete_env(:barkpark, :sandbox_host)

      for host <- ["127.0.0.1", "10.0.0.1", "::1", "[::1]", "0x7f000001", "example.123"] do
        put_endpoint_host(host)

        assert SandboxHost.template() == nil, "expected nil template for PHX_HOST=#{host}"
        assert SandboxHost.suffix() == nil, "expected nil suffix for PHX_HOST=#{host}"
        assert SandboxHost.host_for("abc") == nil, "expected nil host_for for PHX_HOST=#{host}"

        log =
          capture_log(fn ->
            assert SandboxHost.boot_check!() == nil
          end)

        assert log =~ "gives no usable sandbox host family",
               "expected boot_check! warning for PHX_HOST=#{host}, got: #{inspect(log)}"
      end
    end

    test "valid domain and localhost endpoint hosts derive the sandbox family" do
      System.delete_env("BARKPARK_SANDBOX_HOST")
      Application.delete_env(:barkpark, :sandbox_host)

      for host <- ["localhost", "guerrilla.barkpark.cloud", "127.0.0.1.nip.io"] do
        put_endpoint_host(host)

        assert SandboxHost.template() == "{label}.media." <> host
        assert SandboxHost.host_for("abc") == "abc.media." <> host
        assert SandboxHost.boot_check!() == "{label}.media." <> host
      end
    end
  end

  test "prod configures no family: it derives one from the endpoint host" do
    config = Config.Reader.read!(Path.expand("../../config/config.exs", __DIR__), env: :prod)
    refute Keyword.has_key?(Keyword.get(config, :barkpark, []), :sandbox_host)
  end
end

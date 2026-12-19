defmodule Barkpark.PortableDoc.Render.UtilTest do
  # Pure helpers — no DB needed.
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.Render.Util

  describe "escape_html/1" do
    test "escapes all five HTML-significant characters" do
      assert Util.escape_html("a & b < c > d \" e '") ==
               "a &amp; b &lt; c &gt; d &quot; e &#39;"
    end

    test "does not double-escape ampersands already present" do
      # & must be replaced first, so '&amp;' does not become '&amp;amp;'
      assert Util.escape_html("&amp;") == "&amp;amp;"
    end

    test "returns empty string unchanged" do
      assert Util.escape_html("") == ""
    end

    test "passes through plain text with no special chars" do
      assert Util.escape_html("hello world") == "hello world"
    end

    test "fail-soft: non-binary leaf (nil) escapes to empty string" do
      assert Util.escape_html(nil) == ""
    end
  end

  describe "escape_attr/1" do
    test "delegates to escape_html — same output" do
      input = ~s(foo < bar & "baz")
      assert Util.escape_attr(input) == Util.escape_html(input)
    end

    test "fail-soft: non-binary leaf (nil) escapes to empty string" do
      assert Util.escape_attr(nil) == ""
    end
  end

  # Every row lives once, in the pack's spec/safe-url.cases.json; the editor's
  # safe-url test reads the same file. `out: null` means refused, which this
  # reader writes as "#"; a kept URL is written escaped as an attribute.
  @cases_path Path.expand("../../../../priv/portable_doc/spec/safe-url.cases.json", __DIR__)
  @external_resource @cases_path
  @cases @cases_path |> File.read!() |> Jason.decode!() |> Map.fetch!("cases")

  describe "safe_url/1 over the pack's safe-url cases" do
    # A file that lost its rows, or its kept or refused half, would pass every
    # row below and prove nothing.
    test "the cases file holds kept and refused rows, each href once" do
      assert Enum.any?(@cases, &is_binary(&1["out"])), "no kept row in #{@cases_path}"
      assert Enum.any?(@cases, &is_nil(&1["out"])), "no refused row in #{@cases_path}"
      hrefs = Enum.map(@cases, & &1["href"])
      assert hrefs == Enum.uniq(hrefs), "an href is listed twice in #{@cases_path}"
    end

    for {row, index} <- Enum.with_index(@cases) do
      test "row #{index + 1}: #{row["group"]}" do
        %{"href" => href, "out" => out} = unquote(Macro.escape(row))
        want = if is_nil(out), do: "#", else: Util.escape_attr(out)

        assert Util.safe_url(href) == want,
               "safe_url(#{inspect(href)}) returned #{inspect(Util.safe_url(href))}, " <>
                 "row #{unquote(index + 1)} of the pack's safe-url cases says #{inspect(want)}"

        assert Barkpark.PortableDoc.Render.safe_url(href) == want,
               "Render.safe_url/1 no longer delegates to Util.safe_url/1"
      end
    end
  end

  describe "tone_palette/1" do
    test "returns correct colours for success" do
      assert Util.tone_palette("success") == %{bg: "#e7f2ec", fg: "#1e6b52"}
    end

    test "returns correct colours for warning" do
      assert Util.tone_palette("warning") == %{bg: "#f7f0df", fg: "#8a6420"}
    end

    test "returns correct colours for danger" do
      assert Util.tone_palette("danger") == %{bg: "#f7e9e6", fg: "#a63a2e"}
    end

    test "returns correct colours for info" do
      assert Util.tone_palette("info") == %{bg: "#e9eff7", fg: "#2d5e8f"}
    end

    test "returns correct colours for neutral" do
      assert Util.tone_palette("neutral") == %{bg: "#edf0ee", fg: "#4a544f"}
    end

    test "falls back to info palette for unknown tones" do
      assert Util.tone_palette("unknown") == %{bg: "#e9eff7", fg: "#2d5e8f"}
    end

    test "falls back to info palette for nil" do
      assert Util.tone_palette(nil) == %{bg: "#e9eff7", fg: "#2d5e8f"}
    end
  end
end

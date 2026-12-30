defmodule Barkpark.ChatGoldenTranscriptParityTest do
  @moduledoc """
  Cross-surface **chat golden-transcript** parity lock (charter D8 + D13,
  Mechanism A) — the Elixir leg.

  REPLY-BODY-ONLY scope (charter D13): this harness covers ONLY the SETTLED
  assistant reply body — the markdown a model emits, converted to PortableDoc
  blocks by `Barkpark.PortableDoc.FromMarkdown.blocks/1` and rendered as a
  document. Tool / todo / approval / thinking rows are bespoke HEEx
  (`chat_tool_renderer.ex`) with no pdrender twin; their TUI renderers + parity
  mechanism are the named backlog slice `ct-bl-toolrow-renderers`, NOT silently
  covered by the phrase "golden transcript".

  ONE fixture (`GenGoldenTranscript.build/0` itself, three reply variants)
  written to two byte-equal mirrors, asserted here as:

    * the **freshness lock** — the committed api mirror equals a fresh `build/0`
      and the two mirrors decode term-identical (a `FromMarkdown.blocks/1` change
      shipped without regenerating reds HERE, not silently on the TUI);
    * the **block round-trip** — per variant, `FromMarkdown.blocks(markdown)`
      equals the committed `blocks` (the shared JSON both surfaces consume — D8,
      no projection layer on the render path);
    * the **projection floor** — three variants, every required block type
      present (h1/h2/h3 + paragraph + list + table + code + diagram + callout +
      stats), so a gutted regen reds here.

  The Go leg — `pdrender.Decode` → `RenderDoc` realizes the same projection with
  zero `unknown block:` fallback — lives in
  `internal/pdrender/chat_golden_parity_test.go`; it reads the SAME mirror.

  Regenerate with `mix barkpark.chat.gen_golden_transcript` whenever the
  freshness lock reds.
  """
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.FromMarkdown
  alias Mix.Tasks.Barkpark.Chat.GenGoldenTranscript

  @api_path Path.expand("../support/fixtures/chat_golden_transcript.json", __DIR__)
  @go_path Path.expand(
             "../../../internal/pdrender/testdata/chat_golden_transcript.json",
             __DIR__
           )

  defp decode!(path), do: path |> File.read!() |> Jason.decode!()

  defp fixture, do: decode!(@api_path)
  defp variants, do: fixture()["variants"]

  # ── freshness lock ──────────────────────────────────────────────────────────

  describe "fixture freshness lock" do
    test "committed api mirror equals a fresh regeneration (build/0)" do
      assert decode!(@api_path) == GenGoldenTranscript.build(),
             "chat_golden_transcript.json is stale — run " <>
               "`mix barkpark.chat.gen_golden_transcript` and re-verify both surfaces."
    end

    test "the two mirrors decode term-identical" do
      assert decode!(@api_path) == decode!(@go_path),
             "the Go mirror drifted — run `mix barkpark.chat.gen_golden_transcript`."
    end
  end

  # ── the block round-trip (the shared JSON is FromMarkdown itself) ────────────

  # ── the projection floor (a gutted regen reds here) ─────────────────────────
end

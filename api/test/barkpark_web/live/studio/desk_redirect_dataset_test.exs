defmodule BarkparkWeb.Studio.DeskRedirectDatasetTest do
  @moduledoc """
  Desk sends a visitor without a readable workspace seat to sign in.
  The return path preserves the dataset segment through the redirect.
  """
  use BarkparkWeb.ConnCase, async: true

  test "the sign-in redirect preserves the dataset the Desk request named", %{conn: conn} do
    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    scope = "/w/#{ws.slug}/p/#{proj.slug}"

    for dataset <- ["production", "production%FF", "pro/duction", "a b", "a?b#c", "blåbær"] do
      segment = URI.encode(dataset, &URI.char_unreserved?/1)
      target = "#{scope}/d/#{segment}/studio/_desk"
      to = conn |> get(target) |> redirected_to()
      assert %URI{path: "/login", query: query} = URI.parse(to)
      assert %{"return_to" => ^target} = URI.decode_query(query)
      assert [^scope, rest] = String.split(target, "/d/", parts: 2)
      assert [named, "studio", "_desk"] = String.split(rest, "/")
      assert URI.decode(named) == dataset
    end
  end
end

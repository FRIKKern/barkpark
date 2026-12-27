defmodule BarkparkWeb.PostIdentityCallersTest do
  @moduledoc """
  Every caller of `PostIdentity.pressed` / `pressed_in` lives in Studio
  (`lib/barkpark_web/live/studio/`) or its components
  (`lib/barkpark_web/components/`).

  A clause that runs through `pressed` reloads the page on a press without
  the document mark, so its event must be one `bp-array-focus.js` marks.
  `api/assets/paper-editor-host-tests/__press_names_its_document.test.mjs`
  checks that, and it reads only these two folders: both are trigger paths of
  `paper-editor.yml`, so a change in them reruns it. When it read all of
  `lib/`, the workflow's path-filter census reddened main (#36788): listing
  `api/lib/**` would run its ~17 min job on nearly every push.

  This suite has no path filter, so it sees a caller anywhere under `lib/`.
  One outside the two folders would be invisible to the JS check: move it in,
  or widen that check's folders and the workflow's path filter together.
  """
  use ExUnit.Case, async: true

  @lib Path.expand("../../lib", __DIR__)
  @read_by_js ["barkpark_web/live/studio/", "barkpark_web/components/"]
  @call ~r/PostIdentity\.pressed(?:_in)?\(/

  defp callers(files) do
    for {path, source} <- files, Regex.match?(@call, source), do: path
  end

  test "the call match finds pressed and pressed_in, and nothing else" do
    files = [
      {"a.ex", "do: PostIdentity.pressed(params, socket, &f/2)"},
      {"b.ex", "PostIdentity.pressed_in(params, socket, doc, &f/2)"},
      {"c.ex", "alias BarkparkWeb.Studio.StudioLive.PostIdentity"}
    ]

    assert callers(files) == ["a.ex", "b.ex"]
  end

  test "every PostIdentity.pressed caller is in a folder the JS check reads" do
    files =
      for path <- Barkpark.RawPath.wildcard(Path.join(@lib, "**/*.ex")),
          do: {Path.relative_to(path, @lib), Barkpark.RawFile.read!(path)}

    found = callers(files)

    assert length(found) >= 5,
           "found only #{length(found)} callers under lib/: the scan is broken"

    outside =
      Enum.reject(found, fn path -> Enum.any?(@read_by_js, &String.starts_with?(path, &1)) end)

    assert outside == [],
           "these call PostIdentity.pressed outside the folders " <>
             "__press_names_its_document.test.mjs reads: #{inspect(outside)}"
  end
end

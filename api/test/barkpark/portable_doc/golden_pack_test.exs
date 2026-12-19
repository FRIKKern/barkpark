defmodule Barkpark.PortableDoc.GoldenPackTest do
  @moduledoc """
  Freshness lock for the PortableDoc golden pack (`api/priv/portable_doc/goldens/`):
  the committed bytes equal a fresh `Pack.build/0`, file for file, and the pack
  holds what it promises. The stamp is checked too: its keys are fixed and it
  names no commit. It records the render version and hashes of the stylesheet,
  the `portable_doc` catalogues, the raw bytes of `@inputs` and every other pack
  file. The input hash covers raw file bytes, so a comment or a reformat in an
  input moves the stamp even when every other pack file stays the same.
  Regenerate with `MIX_ENV=test mix barkpark.portable_doc.gen_pd_parity`.
  """
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.Render
  alias Barkpark.PortableDoc.Render.Stylesheet
  alias Mix.Tasks.Barkpark.PortableDoc.GenPdParity
  alias Mix.Tasks.Barkpark.PortableDoc.GenPdParity.Pack

  @regen "run `MIX_ENV=test mix barkpark.portable_doc.gen_pd_parity`"
  @api Path.expand("../../..", __DIR__)

  @inputs ~w(lib/barkpark/portable_doc/spec/packs.ex
             lib/mix/tasks/barkpark.portable_doc.gen_golden_email.ex
             lib/mix/tasks/barkpark.portable_doc.gen_pd_parity.ex
             lib/mix/tasks/barkpark.portable_doc.gen_pd_parity.limits.ex
             lib/mix/tasks/barkpark.portable_doc.gen_pd_parity.pack.ex
             test/fixtures/portable_doc/place/01-hero.json
             test/fixtures/portable_doc/place/02-text-image.json
             test/fixtures/portable_doc/place/03-cards.json
             test/fixtures/portable_doc/place/04-actions.json
             test/fixtures/portable_doc/place/05-plate.json
             test/fixtures/portable_doc/place/06-pinned.json
             test/fixtures/portable_doc/place/07-derived.json
             test/fixtures/portable_doc/place/08-relations.json
             test/fixtures/portable_doc/place/09-focal.json
             test/fixtures/portable_doc/place/10-nested.json
             test/support/fixtures/from-markdown.json
             test/support/fixtures/nested-list-carriers.json
             test/support/fixtures/portable-doc-limits.json)

  # The pack syncs to a public repo: no owner names, no internal hosts.
  @private ~r/jarl|pelle|frikk|guerrilla|barkpark-cp|157\.180\.|178\.105\.|89\.167\./i

  defp committed(scope) do
    dir = Pack.dir(scope)

    dir
    |> Path.join("**")
    |> Path.wildcard(match_dot: true)
    |> Enum.reject(&File.dir?/1)
    |> Map.new(&{Path.relative_to(&1, dir), File.read!(&1)})
  end

  setup_all do
    %{committed: committed(:public), fresh: Pack.build(), app: committed(:app)}
  end

  test "the private pack and its stamp match a fresh build", %{app: app} do
    fresh = Pack.build(:app)
    assert Enum.sort(Map.keys(app)) == Enum.sort(Map.keys(fresh))
    for {file, bytes} <- fresh, do: assert(app[file] == bytes, "#{file} is stale — #{@regen}")
  end

  test "public goldens use only types from the public schemas, including nested blocks", %{
    committed: c
  } do
    spec = Path.join(@api, "priv/portable_doc/spec")

    schemas = [
      Path.join(spec, "core.schema.json") | Path.wildcard(Path.join(spec, "packs/*.schema.json"))
    ]

    assert length(schemas) == 3

    schemas = Enum.map(schemas, &Jason.decode!(File.read!(&1)))

    public =
      for schema <- schemas,
          type <- Map.keys(schema["definitions"]["blocks"]),
          do: type

    assert Enum.sort(public) == Pack.types(:public)
    # Inline nodes, marks and the api-endpoint parameter are not blocks.
    names = Enum.flat_map(schemas, & &1["properties"]["type"]["enum"])
    allowed = MapSet.new(names ++ ~w(text strong em link bold annotation tag string))

    for {path, bytes} <- c, String.ends_with?(path, ".json") do
      unknown = unknown_types(Jason.decode!(bytes), allowed)
      assert unknown == [], "#{path} contains #{inspect(unknown)}"
    end
  end

  defp unknown_types(map, allowed) when is_map(map) do
    type = map["type"]
    here = if is_binary(type) and type not in allowed, do: [type], else: []
    here ++ unknown_types(Map.values(map), allowed)
  end

  defp unknown_types(list, allowed) when is_list(list),
    do: Enum.flat_map(list, &unknown_types(&1, allowed))

  defp unknown_types(_, _), do: []

  test "public email wraps the core examples and every public block", %{committed: public} do
    html = public["email.html"]
    assert String.starts_with?(html, ~s(<div style="max-width:600px;))
    assert String.ends_with?(html, "</div>")

    for level <- 1..3, do: assert(html =~ "<h#{level} ")

    for type <- Pack.types(:public) do
      fragment = Render.render_block(GenPdParity.input(type), %{style: :email})
      assert fragment != "" and html =~ fragment, "missing email block: #{type}"
    end

    refute html =~ "embedded body"
  end

  test "the split retains every limit case exactly once", %{committed: public, app: app} do
    source = GenPdParity.Limits.fixture() |> File.read!() |> Jason.decode!()

    for key <- ~w(docs edges) do
      entries = Enum.flat_map([public, app], &Jason.decode!(&1["limit-docs.json"])[key])
      assert Enum.sort(entries) == Enum.sort(source[key])
    end
  end

  test "the committed pack holds exactly the files a fresh build writes", %{
    committed: c,
    fresh: f
  } do
    assert Enum.sort(Map.keys(c)) == Enum.sort(Map.keys(f)),
           "the pack's file set is stale — #{@regen}"
  end

  test "every committed file, the stamp included, is byte-identical to a fresh build", %{
    committed: c,
    fresh: f
  } do
    stale = for {path, bytes} <- f, c[path] != bytes, do: path
    assert stale == [], "stale pack files #{inspect(stale)} — #{@regen}"
  end

  test "the stamp names what decides the bytes and no commit", %{committed: c} do
    stamp = Jason.decode!(c["stamp.json"])

    assert Enum.sort(Map.keys(stamp)) ==
             ~w(files gettext_sha256 inputs inputs_sha256 render_version stylesheet_sha256)

    assert stamp["render_version"] == Render.body_html_render_version()
    assert stamp["stylesheet_sha256"] == sha256(Stylesheet.css())

    gettext = Path.join(@api, "priv/gettext")

    catalogues =
      gettext
      |> Path.join("*/LC_MESSAGES/portable_doc.po")
      |> Path.wildcard()
      |> Enum.map(&Path.relative_to(&1, gettext))

    assert Enum.sort(catalogues) ==
             Enum.sort(
               for l <- Barkpark.Tenancy.known_locales(),
                   do: "#{String.replace(l, "-", "_")}/LC_MESSAGES/portable_doc.po"
             )

    assert stamp["gettext_sha256"] == tree_sha256(catalogues, gettext)

    assert stamp["inputs"] == @inputs
    assert stamp["inputs_sha256"] == tree_sha256(@inputs, @api)
  end

  # #36632: the stamp reads the `portable_doc` domain only, so a Studio string
  # cannot make the six conformance reports stale. Both directions run on a copy
  # of the real catalogues.
  describe "gettext_sha256 reads the portable_doc domain only" do
    setup do
      root = Path.join(System.tmp_dir!(), "pd-stamp-#{System.unique_integer([:positive])}")
      File.cp_r!(Path.join(@api, "priv/gettext"), root)
      on_exit(fn -> File.rm_rf!(root) end)
      %{root: root, before: Pack.stamp(%{}, root)}
    end

    test "a new default-domain msgid leaves the stamp unchanged", %{root: root, before: before} do
      for path <- [
            "default.pot",
            "en/LC_MESSAGES/default.po",
            "nb_NO/LC_MESSAGES/default.po",
            "nb_NO/LC_MESSAGES/errors.po"
          ] do
        File.write!(Path.join(root, path), ~s(\nmsgid "A Studio-only string"\nmsgstr ""\n), [
          :append
        ])
      end

      assert Pack.stamp(%{}, root) == before
    end

    test "a portable_doc msgid change changes the stamp", %{root: root, before: before} do
      po = Path.join(root, "nb_NO/LC_MESSAGES/portable_doc.po")
      text = File.read!(po)
      assert text =~ ~s(msgid "Total"\n)
      File.write!(po, String.replace(text, ~s(msgid "Total"\n), ~s(msgid "Sum"\n)))

      after_stamp = Pack.stamp(%{}, root)
      assert after_stamp["gettext_sha256"] != before["gettext_sha256"]
      assert Map.delete(after_stamp, "gettext_sha256") == Map.delete(before, "gettext_sha256")
    end

    test "a tree with no portable_doc catalogue raises instead of hashing nothing" do
      root = Path.join(System.tmp_dir!(), "pd-stamp-empty-#{System.unique_integer([:positive])}")
      File.mkdir_p!(Path.join(root, "en/LC_MESSAGES"))
      on_exit(fn -> File.rm_rf!(root) end)
      assert_raise RuntimeError, ~r/no portable_doc\.po/, fn -> Pack.gettext_sha256(root) end
    end
  end

  test "the stamp hashes every pack file", %{fresh: f} do
    stamp = Jason.decode!(f["stamp.json"])

    assert Enum.sort(Map.keys(stamp["files"])) ==
             f |> Map.keys() |> List.delete("stamp.json") |> Enum.sort()

    for {path, sha} <- stamp["files"], do: assert(sha == sha256(f[path]), path)
  end

  test "the pack holds every part, none of them empty", %{committed: c} do
    count = fn prefix -> Enum.count(Map.keys(c), &String.starts_with?(&1, prefix)) end
    locales = length(Barkpark.Tenancy.known_locales())

    assert count.("blocks/") == 46
    assert count.("locales/") == locales
    assert count.("pages/") == 2 * locales
    assert count.("i18n/") == locales
    assert count.("ops/") == 14
    assert count.("place/") == 10
    assert count.("from-markdown/") == 14

    for path <-
          ~w(stamp.json fragments.json email.html css/paper-surface.css css/code-tokens.css css/place.css
                   nested-list-carriers.json canvas-forbidden-classes.json),
        do: assert(byte_size(Map.get(c, path, "")) > 0, "#{path} is missing or empty")

    for {path, bytes} <- c, do: assert(byte_size(bytes) > 0, "#{path} is empty")
  end

  test "each mirror case belongs to exactly one pack", %{committed: public, app: app} do
    assert Enum.sort(Pack.types(:public) ++ Pack.types(:app)) == GenPdParity.types()

    for {scope, c} <- [public: public, app: app], type <- Pack.types(scope) do
      mirror = Path.join(hd(GenPdParity.mirror_dirs()), GenPdParity.filename(type))

      assert Jason.decode!(c["blocks/#{GenPdParity.filename(type)}"]) ==
               Jason.decode!(File.read!(mirror)),
             type
    end
  end

  test "every reader page carries its theme, lang, the pinned nonce and every block", %{
    committed: c
  } do
    for locale <- Barkpark.Tenancy.known_locales(), theme <- ~w(light dark) do
      page = c["pages/#{theme}-#{locale}.html"]
      assert page =~ ~s(<html data-theme="#{theme}" data-bp-theme="evergreen" lang="#{locale}">)
      assert page =~ ~s(content="pack-csrf-token")
      assert page =~ ~s(nonce="parity-nonce")
      assert page =~ Stylesheet.css()

      ids = for [_, id] <- Regex.scan(~r/data-block-id="([^"]+)"/, page), do: id
      assert ids == Pack.types(:public)
    end
  end

  test "the fragments map paints every in-scope type, a figure as its child", %{committed: c} do
    fragments = Jason.decode!(c["fragments.json"])
    assert Enum.sort(Map.keys(fragments)) == Pack.types(:public)
    child = GenPdParity.input("figure")["child"]
    assert fragments["figure"] == Render.render_block(child, %{style: :article})
  end

  test "the i18n maps carry the canvas words in each locale", %{committed: c} do
    en = Jason.decode!(c["i18n/paper-canvas.en.json"])
    nb = Jason.decode!(c["i18n/paper-canvas.nb-NO.json"])
    assert Map.keys(en) == Map.keys(nb)
    assert map_size(en) > 100
    assert en["Yes"] == "Yes"
    assert nb["Yes"] == "Ja"
  end

  test "building the pack leaves the caller's CSRF token alone" do
    Process.put(:plug_masked_csrf_token, "caller-token")
    Pack.build()
    assert Plug.CSRFProtection.get_csrf_token() == "caller-token"
  end

  test "no pack file names an owner or an internal host", %{committed: c} do
    leaks = for {path, bytes} <- c, Regex.match?(@private, bytes), do: path
    assert leaks == [], "pack files leak private names: #{inspect(leaks)}"
  end

  defp sha256(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

  defp tree_sha256(names, root) do
    names
    |> Enum.sort()
    |> Enum.map_join(&(&1 <> "\0" <> File.read!(Path.join(root, &1))))
    |> sha256()
  end
end

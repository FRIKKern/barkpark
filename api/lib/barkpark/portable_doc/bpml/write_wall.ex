defmodule Barkpark.PortableDoc.Bpml.WriteWall do
  @moduledoc """
  A BPML push may not change what its pull did not show.

  The pull prints a VIEW of the stored row S (`Papers.BpmlView`: anonymous
  redaction, task blocks resolved, label fields redacted), and the printer
  spells only part of each block. Whatever S holds that the view's print does
  not carry is UNSHOWN: the author never saw it, so a push may not remove or
  rewrite it.

  ## What is unshown

  Per stored top-level block: the content of `Canonical.normalize(s)` missing
  from `parse(print(v))`, where `v` is the view block with the same id (by
  position when S has no ids or repeats one). One direction only: what the
  view adds (resolved task rows) is ignored. Every key counts, at every depth,
  by full equality, so a key nobody listed is content; a list the view prints
  shorter is missing its tail. No key is exempt. A stored block with no view
  block, or whose view does not print and parse back to one block, is unshown
  whole.

  `normalize` is the spelling equivalence: a stored spelling the print merely
  re-spells (an alias key, a string heading level) is shown. Each of its rules
  fires on an exact key set and drops no content: a key it removes holds
  nothing (nil, false or empty), or its body moves whole to another key or
  node; its sweep over the stored-document fixtures (`BpmlStoredDocuments`)
  holds that it loses nothing, so a spelling it misses refuses an edit and
  never loses content.

  ## The rule

  A stored block that holds unshown content must come out of the push
  byte-equal to S: exactly one top-level block with its id, equal to the stored
  block. So editing it, deleting it, moving it into a container or re-adding
  it without its id is refused with 422 `bpml_unshown`, naming the block and
  the first unshown path; pushing any id twice is refused first, with 422
  `bpml`. A stored block with no id, or
  one whose id S already repeats, cannot be matched, so any push that changes
  the document is refused when it holds unshown content. Blocks that hold
  none are written from the push as before.

  The rule reads per list item too (`WriteWall.Items`): unshown content inside
  a stored list item with an id is kept when the block with the same id holds
  that item once, with its id, and the content byte-equal in canonical
  spelling. `Bpml.ListItems.carry/2` brings it back on push, so the item may
  be edited where the pull showed it. The read of an old copy (below) keeps
  the block rule whole.

  The check runs inside `Papers.BpmlView.push/3`, after
  `Bpml.CalloutBody.resolve/4` and before any op derives, on the blocks the
  push would write (`Diff.target/3`). It compares against the blocks the
  pull's own bytes read back as, so a `<kept>` line or a callout body counts
  as shown exactly as the pull printed it. The sync write then asks the
  chokepoint to keep every top-level block the ops did not touch as stored
  (`Papers.KeepUntouched`), so a protected block in an older shape (bare-string
  list items, `{"text"}` items) keeps its bytes too; the corpus test asserts
  that on the row the write left.

  ## Paper fields

      field        shown in the pull                 written by a push   rule
      slug         yes                               no (path identity)  must match the path
      title        `<paper title>`, from the heading no (derived)        the attribute is ignored
      description  unless the schema hides it        no                  hidden + changed: refused
      tags         unless the schema hides it        no                  hidden + changed: refused

  A push that sets a description or tags the view hid is refused rather than
  ignored, so bp never reports a hidden-field edit as landed.

  ## A view that changed at the same rev

  Every push is judged against the view its copy was pulled under. The rev
  counts content writes only, so the view can change while it stays: a schema
  makes a hidden field public, or a printer change shows more of a block. The
  pull answers the fingerprint of its bytes (`x-bpml-view`); bp keeps it with
  the anchor and sends it back as `bpmlView`; a push whose fingerprint is not
  the row's current one is refused with 412, and an applied push answers the
  new one. An explicit matching `ifRev` also permits changes to blocks fully
  visible to the reader if the schema generations still match the revision.
  Without either proof, a replacement is indistinguishable from
  filling a field that was hidden at pull time. The final target must keep
  every stored block intact. A copy can still add or reorder whole blocks.

  A copy that carries no fingerprint is read by what its blocks lack
  (`older_view/3`), since nothing stored says what its view hid (a schema row
  keeps no history and is deleted outright, and a named type it inlines
  changes on its own row): a block that lacks anything the view shows now, nested
  blocks matched by id, may have been pulled where the view hid it, so it
  keeps its stored bytes when it spells as the view without it (the answer
  says so in a note), and is refused with 412, naming the block and the
  first such path, when it changed anything else. A form
  the printer began to show at a print number (`Bpml.PrintMark`) is read from
  the copy's print mark too, as far as the mark is believed: a block that
  holds content the copy did not show comes home unchanged or the push is
  refused. A pull through another perspective or tenant scope than
  `bp paper pull`'s can print another view; when it does, its push answers
  412.

  The pull golden test fails when the print of any corpus shape or block
  golden changes, and names this rule.
  """

  alias Barkpark.PortableDoc.Bpml
  alias Barkpark.PortableDoc.Bpml.{Canonical, Diff}
  alias Barkpark.PortableDoc.Bpml.WriteWall.Items

  @code "bpml_unshown"
  @match_key hd(Diff.match_keys())

  @doc "The error code a refused push answers."
  @spec code() :: String.t()
  def code, do: @code

  @doc """
  `:ok` when the copy was pulled from the view the row prints now: `current`
  is the fingerprint of that print, `pulled` the one the copy carries back
  (`bpmlView`). A copy without it (a bp from before it) is read against its
  view by what its blocks lack (`older_view/3`).
  """
  @spec same_view(String.t(), String.t() | nil) :: :ok | {:refused, map()}
  def same_view(_current, nil), do: :ok
  def same_view(current, current), do: :ok

  def same_view(_current, _pulled), do: view_changed()

  @doc "Refuse an edit that cannot establish a readable view."
  def view_changed do
    {:refused,
     %{
       code: "precondition_failed",
       message: "the readable view of this paper changed since your pull",
       hint: "bp paper pull to get the current text, re-apply your edit, push again"
     }}
  end

  @doc """
  After restoring omitted content, a copy without a fingerprint or ifRev may only
  add or reorder blocks. Compare the final blocks including nested content
  and ids so changing an id cannot turn a replacement into a safe insertion.
  """
  @spec check_target_view(
          [map()],
          [map()],
          String.t() | nil | {:revision, list() | nil} | {:editor, list() | nil, list() | nil}
        ) ::
          :ok | {:refused, map()}

  # A LiveView can prove visibility at both ends of the edit. Protect
  # anything missing from either projection, including nested fields.
  def check_target_view(stored, target, {:editor, opened, current}) do
    with :ok <- check_target_view(stored, target, {:revision, opened}),
         do: check_target_view(stored, target, {:revision, current})
  end

  # After checking the revision and its visibility epochs, compare each block
  # with the current reader projection before allowing it to change. Redaction
  # drops keys but preserves positions. Keep the entire block protected when
  # even one nested field is hidden, or when the view cannot be aligned.
  def check_target_view(stored, target, {:revision, shown}) do
    protected =
      if is_list(shown) and length(shown) == length(stored) do
        for {block, visible} <- Enum.zip(stored, shown), block !== visible, do: block
      else
        stored
      end

    check_target_view(protected, target, nil)
  end

  def check_target_view(stored, target, nil) do
    case stored -- target do
      [] ->
        :ok

      [_ | _] ->
        {:refused,
         %{
           code: "precondition_failed",
           message:
             "changing or removing an existing block requires the view fingerprint from your pull",
           hint: "update bp, then run bp paper pull and re-apply your edit with bpmlView"
         }}
    end
  end

  def check_target_view(_stored, _target, view) when is_binary(view), do: :ok

  @doc """
  A copy without its pull's fingerprint, read against a view that may have
  printed it (`Papers.BpmlView.push/3` asks for every such copy); this
  answers which blocks the copy may have been pulled where the view hid part
  of them. So a copy without the fingerprint cannot empty a field the view
  shows now: the block keeps it, and a note says to pull with a bp that sends
  `bpmlView`. `pulled` is the
  blocks the current view's bytes read back as, `before` the same print as
  far as the copy's print mark is believed (`Bpml.PrintMark.believed/1`), and
  `pushed` the copy's blocks.

  A view hides by dropping keys, and keeps every list's length, so no schema
  name decides it: a pushed block with an id that `stored`, `pulled` and
  `pushed` each hold once lacks a path when `before` holds something there
  and the block holds nothing (absent or empty), at any key and depth but the
  match key. Lists pair up by their items' ids where `before`'s items each
  carry a distinct one (so a sibling added, moved or deleted beside a block
  is seen), by position where they keep their length, and otherwise a key
  `before`'s items hold that none of the block's items holds is lacked. A
  block that lacks a path is the `pulled` block when it spells as `before`
  without those paths, so the push keeps it as stored and a note says so;
  any other change to it is refused (412), with the paths it lacks.
  `{:ok, pushed, notes}`.
  """
  @spec older_view([map()], {[map()], [map()]}, [map()]) ::
          {:ok, [map()], [String.t()]} | {:refused, map()}
  def older_view(stored, {pulled, before}, pushed) do
    once = fn blocks ->
      for(%{"id" => id} = b <- blocks, is_binary(id), do: {id, b}) |> single()
    end

    {stored_by_id, pulled_by_id, before_by_id} = {once.(stored), once.(pulled), once.(before)}
    pushed_ids = once.(pushed)

    pushed
    |> Enum.reduce_while({[], []}, fn b, {acc, notes} ->
      with %{"id" => id} when is_binary(id) <- b,
           true <- Map.has_key?(pushed_ids, id),
           {:ok, _s} <- Map.fetch(stored_by_id, id),
           {:ok, v} <- Map.fetch(pulled_by_id, id),
           {:ok, w} <- Map.fetch(before_by_id, id),
           {:ok, shown} <- reprint(w),
           {:ok, back} <- reprint(b),
           true <- shown != back,
           {[_ | _] = paths, hidden} <- hide(shown, back, "") do
        where = Enum.map(paths, &("blocks[#{index(stored, id)}]" <> &1))

        if reprint(hidden) == {:ok, back} do
          note =
            ~s(block "#{id}" was kept as stored: your copy lacks #{hd(where)}, which the view shows now; pull again to change it, with a bp that sends bpmlView)

          {:cont, {[v | acc], [note | notes]}}
        else
          {:halt, {:refused, older_view_refusal(id, where)}}
        end
      else
        _ -> {:cont, {[b | acc], notes}}
      end
    end)
    |> case do
      {:refused, _body} = refused -> refused
      {blocks, notes} -> {:ok, Enum.reverse(blocks), Enum.reverse(notes)}
    end
  end

  defp single(pairs) do
    pairs
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.flat_map(fn
      {id, [b]} -> [{id, b}]
      _repeated -> []
    end)
    |> Map.new()
  end

  defp index(stored, id), do: Enum.find_index(stored, &(is_map(&1) and &1["id"] == id))

  defp older_view_refusal(id, [first | _] = where) do
    %{
      code: "precondition_failed",
      message:
        ~s(the readable view of this paper shows #{first} now, which your copy lacks, so a push may not change block "#{id}"),
      hint:
        "bp paper pull to get the current text, re-apply your edit, push again (a bp that sends bpmlView tells the two apart)",
      paths: where
    }
  end

  @empty [nil, "", [], %{}]

  # `shown` with every path taken out that `back` lacks (absent or empty where
  # `shown` holds something), and those paths. A view never hides the match
  # key, so a lacked id is a change, not a hide.
  defp hide(%{} = shown, %{} = back, path) do
    Enum.reduce(Enum.sort(shown), {[], %{}}, fn {k, sv}, {paths, acc} ->
      p = "#{path}.#{k}"

      cond do
        sv in @empty or k in Diff.match_keys() ->
          {paths, Map.put(acc, k, sv)}

        Map.get(back, k) in @empty ->
          {paths ++ [p], acc}

        true ->
          {sub, hidden} = hide(sv, Map.get(back, k), p)
          {paths ++ sub, Map.put(acc, k, hidden)}
      end
    end)
  end

  defp hide(shown, back, path) when is_list(shown) and is_list(back) do
    cond do
      keyed?(shown) -> hide_by_id(shown, back, path)
      length(shown) == length(back) -> hide_by_position(shown, back, path)
      true -> {unpaired(shown, back, path), shown}
    end
  end

  defp hide(shown, _back, _path), do: {[], shown}

  # Items each carrying a distinct id: a block list. Its items pair up by id,
  # whatever was added, moved or deleted around them; an item `back` drops
  # lacks nothing (a view keeps every item), and is left as shown.
  defp keyed?([_ | _] = items) do
    ids = Enum.map(items, &(is_map(&1) && &1[@match_key]))
    Enum.all?(ids, &(is_binary(&1) and &1 != "")) and Enum.uniq(ids) == ids
  end

  defp keyed?(_items), do: false

  defp hide_by_id(shown, back, path) do
    back_by_id =
      for(%{} = b <- back, id = b[@match_key], is_binary(id), do: {id, b}) |> single()

    shown
    |> Enum.with_index()
    |> Enum.map(fn {s, i} ->
      case Map.fetch(back_by_id, s[@match_key]) do
        {:ok, b} -> hide(s, b, "#{path}[#{i}]")
        :error -> {[], s}
      end
    end)
    |> Enum.unzip()
    |> then(fn {paths, hidden} -> {List.flatten(paths), hidden} end)
  end

  defp hide_by_position(shown, back, path) do
    shown
    |> Enum.zip(back)
    |> Enum.with_index()
    |> Enum.map(fn {{s, b}, i} -> hide(s, b, "#{path}[#{i}]") end)
    |> Enum.unzip()
    |> then(fn {paths, hidden} -> {List.flatten(paths), hidden} end)
  end

  # Items with no ids at another length: they cannot pair up, so a key the
  # shown items hold that no pushed item holds is lacked, and the list cannot
  # spell as the view without it (it stays as shown).
  defp unpaired(shown, back, path) do
    held = for %{} = b <- back, {k, v} <- b, v not in @empty, into: MapSet.new(), do: k

    for {%{} = s, i} <- Enum.with_index(shown),
        {k, v} <- Enum.sort(s),
        v not in @empty and k not in Diff.match_keys() and not MapSet.member?(held, k),
        do: "#{path}[#{i}].#{k}"
  end

  @doc """
  The blocks a push of `pushed` writes over `stored` (`Diff.target/3`, against
  `pulled`, the blocks the pull's bytes read back as), or the refusal when
  they change what the pull did not show, or repeat a top-level id.
  `items: false` reads blocks whole, without the per-item rule
  (`WriteWall.Items`), as the read of an old copy does.
  """
  @spec target([map()], [map()], [map()], keyword()) :: {:ok, [map()]} | {:refused, map()}
  def target(stored, pulled, pushed, opts \\ []) do
    with :ok <- unique_ids(pushed, stored),
         result = Diff.target(stored, pushed, pulled),
         :ok <- check(stored, pulled, result, opts),
         do: {:ok, result}
  end

  @doc "Reject ambiguous top-level block ids on both push and direct ingest."
  @spec unique_ids([map()], [map()]) :: :ok | {:refused, map()}
  def unique_ids(pushed, stored) do
    case repeated(pushed) do
      [] ->
        :ok

      [id | _] ->
        if id in repeated(stored),
          do:
            bpml_error(
              ~s(block id "#{id}" appears twice in the stored paper, so a push cannot tell those blocks apart),
              "give one of them a new id in the editor, then pull again"
            ),
          else:
            bpml_error(
              ~s(block id "#{id}" appears twice in the pushed document),
              "give each block its own id, or leave the id off a new block"
            )
    end
  end

  defp repeated(blocks) do
    ids = for %{"id" => id} when is_binary(id) <- blocks, do: id
    ids -- Enum.uniq(ids)
  end

  defp bpml_error(message, hint), do: {:refused, %{code: "bpml", message: message, hint: hint}}

  @doc """
  `:ok`, or the 422 refusal for a push whose `result` blocks change content of
  `stored` that `pulled` (the blocks the pull's bytes read back as) does not
  carry.
  """
  @spec check([map()], [map()], [map()], keyword()) :: :ok | {:refused, map()}
  def check(stored, pulled, result, opts \\ [])
      when is_list(stored) and is_list(pulled) and is_list(result) do
    items? = Keyword.get(opts, :items, true)

    if stored == result do
      :ok
    else
      stored
      |> Enum.with_index()
      |> Enum.find_value(:ok, fn {s, i} -> refusal(s, i, {stored, pulled, result}, items?) end)
    end
  end

  @doc """
  The paths in a stored block that the view block's print does not carry; `[]`
  when it shows everything. `shown` nil means the view has no such block.
  """
  @spec unshown(term(), term()) :: [String.t()]
  def unshown(_stored, nil), do: [""]

  def unshown(stored, shown) do
    case reprint(shown) do
      {:ok, back} -> missing_from(stored, back)
      :error -> [""]
    end
  end

  # What the stored block holds that `back` (a block as a print reads back)
  # lacks, in the stored block's canonical spelling.
  defp missing_from(_stored, nil), do: [""]

  defp missing_from(stored, back),
    do: stored |> List.wrap() |> Canonical.normalize() |> hd() |> missing(back, "")

  @doc """
  `:ok`, or the 422 refusal for a push that sets a label field (`description`,
  `tags`) the view hid. `stored` is the row's content, `view_fields` the
  redacted fields the pull printed, `parsed` the pushed document.
  """
  @spec check_fields(map(), map(), map()) :: :ok | {:refused, map()}
  def check_fields(stored, view_fields, parsed) do
    hidden =
      if not is_nil(parsed["ifRev"]) and is_nil(parsed["bpmlView"]) do
        # The revision can stand in only for fields the reader saw intact.
        # Omitted fields are carried forward, while explicit empty values
        # can clear a label. Compare nested values too (e.g. partial tags).
        for {key, value} <- parsed,
            key not in ~w(blocks bpmlView ifRev),
            not is_nil(value) and Map.has_key?(stored, key),
            value !== stored[key] and Map.fetch(stored, key) != Map.fetch(view_fields, key),
            do: key
      else
        for key <- ~w(description tags),
            Map.has_key?(stored, key) and not Map.has_key?(view_fields, key),
            parsed[key] not in [nil, "", []],
            do: key
      end

    case hidden do
      [] ->
        :ok

      [key | _] ->
        {:refused,
         %{
           code: @code,
           message: "this text cannot show the paper's #{key}, so a push cannot change it",
           hint: "pull again and leave <#{key}> out, or change it in the editor",
           paths: Enum.map(hidden, &"paper.#{&1}")
         }}
    end
  end

  # ── the per-block rule ──────────────────────────────────────────────────────

  defp refusal(s, i, {stored, pulled, result}, items?) do
    id = if is_map(s), do: s["id"]
    matched? = is_binary(id) and Enum.count(stored, &(is_map(&1) and &1["id"] == id)) == 1

    kept? =
      if matched?,
        do: Enum.filter(result, &(is_map(&1) and &1["id"] == id)) == [s],
        else: false

    if kept? do
      nil
    else
      paths = missing_from(s, pulled_block(s, i, matched?, stored, pulled))
      paths = if matched? and items?, do: Items.uncovered(paths, s, result), else: paths

      case paths do
        [] -> nil
        [first | _] = paths -> refuse(i, id, first, paths)
      end
    end
  end

  defp pulled_block(s, _i, true, _stored, pulled),
    do: Enum.find(pulled, &(is_map(&1) and &1["id"] == s["id"]))

  defp pulled_block(_s, i, false, stored, pulled) do
    if length(pulled) == length(stored), do: Enum.at(pulled, i)
  end

  defp refuse(i, id, first, paths) do
    where = "blocks[#{i}]" <> first
    block = if is_binary(id), do: ~s(block "#{id}"), else: "block #{i + 1} (it has no id)"

    {:refused,
     %{
       code: @code,
       message:
         "this text cannot show #{where}, so a push may not change #{block}: it would lose what the pull left out",
       hint: "pull again and leave that block as it is, or change it in the editor",
       paths: Enum.map(paths, &("blocks[#{i}]" <> &1))
     }}
  end

  defp reprint(shown) do
    case Bpml.parse_blocks(Bpml.print_blocks([shown])) do
      {:ok, [back]} -> {:ok, back}
      _ -> :error
    end
  rescue
    _ -> :error
  end

  # What `s` holds that `v` lacks, by path. One direction: keys only `v` has
  # are ignored; a shorter list misses its tail.
  defp missing(%{} = s, %{} = v, path) do
    Enum.flat_map(Enum.sort(s), fn {k, sv} ->
      case Map.fetch(v, k) do
        {:ok, vv} -> missing(sv, vv, "#{path}.#{k}")
        :error -> ["#{path}.#{k}"]
      end
    end)
  end

  defp missing(s, v, path) when is_list(s) and is_list(v) do
    s
    |> Enum.with_index()
    |> Enum.flat_map(fn {x, i} ->
      case Enum.fetch(v, i) do
        {:ok, y} -> missing(x, y, "#{path}[#{i}]")
        :error -> ["#{path}[#{i}]"]
      end
    end)
  end

  defp missing(s, s, _path), do: []
  defp missing(_s, _v, path), do: [path]
end

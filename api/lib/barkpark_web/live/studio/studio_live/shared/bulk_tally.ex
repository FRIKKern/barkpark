defmodule BarkparkWeb.Studio.StudioLive.Shared.BulkTally do
  @moduledoc """
  A Studio list's bulk publish or unpublish, counted (`Shared.bulk_action/2`):
  each document's result folded in with `add/2`, and the flash that says what
  the batch did with `flash/3`. Moved out of `StudioLive.Shared`, which is
  over its size budget.

  `walled` counts label-spine rejections apart from plugin halts and generic
  failures (authoring-excellence D14): a wall rejection carries a fix and must
  say so ("cancelled by plugin rules" would misattribute it, "failed" would
  hide it). The first rejection's detail rides the flash, so the author sees
  a concrete field, rule and fix, not just a count. `taken` holds each paper
  whose public `/papers/<slug>` another project owns (`Papers.SlugOwner`):
  the flash names them, as the single publish does (task-68f4d06aaf347ded).

  The slug-owner sentences live here, in the page's locale (`gettext`), for
  the Studio and desk bulk runs and the single publish (task-dde11dc316d0267b).
  The API keeps `SlugOwner.message/1`, in English.
  """

  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Content.SessionPublish
  alias BarkparkWeb.Studio.PublishReview
  alias BarkparkWeb.Studio.StudioLive.Shared

  defstruct ok: 0,
            halted: 0,
            err: 0,
            err_detail: nil,
            walled: 0,
            wall_detail: nil,
            unchanged: 0,
            taken: []

  @type t :: %__MODULE__{}

  @doc "Fold one document's publish or unpublish result into the tally."
  @spec add(t(), term()) :: t()
  def add(t, {:ok, _}), do: %{t | ok: t.ok + 1}
  def add(t, {:error, {:halted, _}}), do: %{t | halted: t.halted + 1}
  def add(t, {:error, {:label_spine, details}}), do: wall(t, details)

  # The E3/E4 wall shapes (authoring-excellence D80): an unknown-tag or
  # near-duplicate rejection is a WALL block, not a generic failure.
  def add(t, {:error, {:unknown_tag, payload}}), do: wall(t, payload)
  def add(t, {:error, {:duplicate_of, payload}}), do: wall(t, payload)

  def add(t, {:error, {:slug_taken, %{slug: slug}}}) when is_binary(slug),
    do: %{t | taken: [slug | t.taken]}

  def add(t, {:error, {:schema_validation_failed, errors, _findings}}),
    do: %{t | err: t.err + 1, err_detail: t.err_detail || Shared.format_field_errors(errors)}

  def add(t, {:error, {:session_conflict, conflict}}),
    do: %{t | err: t.err + 1, err_detail: t.err_detail || SessionPublish.text(conflict)}

  def add(t, {:error, {:draft_behind_published, behind}}),
    do: %{t | err: t.err + 1, err_detail: t.err_detail || PublishReview.behind_text(behind)}

  # Nothing to do is not a failure: publishing a document with no draft
  # (already published, no pending changes) or unpublishing one that is not
  # published. It used to be counted "failed".
  def add(t, {:error, :not_found}), do: %{t | unchanged: t.unchanged + 1}
  def add(t, _result), do: %{t | err: t.err + 1}

  defp wall(t, details),
    do: %{
      t
      | walled: t.walled + 1,
        wall_detail: t.wall_detail || Shared.format_wall_details(details)
    }

  @doc """
  The flash for `total` documents asked for, `kind` being `:publish` or
  `:unpublish`, in the page's locale (task-94302ea02230b040), the wall's
  detail included (`WallText`). The documents left alone
  (`unchanged`) are `skip_note/3`'s.
  """
  @spec flash(t(), :publish | :unpublish, non_neg_integer()) :: String.t()
  def flash(%__MODULE__{} = t, kind, total) do
    %{ok: ok, halted: halted, err: err, walled: walled} = t
    head = done(kind, ok, total)

    base =
      cond do
        walled > 0 ->
          head <>
            ". " <>
            gettext("%{n} blocked by the publish wall — %{reason}",
              n: walled,
              reason: to_string(t.wall_detail)
            ) <> paren(halted > 0 && cancelled(halted)) <> paren(err > 0 && failed(t))

        halted > 0 ->
          head <> ". " <> cancelled(halted) <> paren(err > 0 && failed(t)) <> "."

        err == 0 ->
          head

        true ->
          head <> paren(failed(t))
      end

    taken_note(base, Enum.reverse(t.taken))
  end

  defp done(:publish, ok, total),
    do: gettext("Published %{done} of %{total}", done: ok, total: total)

  defp done(:unpublish, ok, total),
    do: gettext("Unpublished %{done} of %{total}", done: ok, total: total)

  defp cancelled(n), do: gettext("%{n} cancelled by plugin rules", n: n)
  defp failed(%{err: n, err_detail: nil}), do: gettext("%{n} failed", n: n)

  defp failed(%{err: n, err_detail: reason}),
    do: gettext("%{n} failed: %{reason}", n: n, reason: reason)

  defp paren(false), do: ""
  defp paren(said), do: " (" <> said <> ")"

  @doc """
  The sentences a bulk flash adds for the documents it did not act on, never
  counted as failures and always saying why: `unchanged` had nothing to do,
  `referenced` (unpublish only) are still referenced by other documents.
  Empty, or each sentence led by a space.
  """
  @spec skip_note(:publish | :unpublish, non_neg_integer(), non_neg_integer()) :: String.t()
  def skip_note(kind, unchanged, referenced) do
    nothing =
      cond do
        unchanged == 0 ->
          ""

        kind == :publish ->
          " " <> gettext("%{n} had no draft changes to publish.", n: unchanged)

        true ->
          " " <>
            ngettext("%{n} was not published.", "%{n} were not published.", unchanged,
              n: unchanged
            )
      end

    refs =
      if referenced == 0,
        do: "",
        else:
          " " <>
            ngettext(
              "%{n} skipped: still referenced by other documents — open it to review the " <>
                "references before unpublishing.",
              "%{n} skipped: still referenced by other documents — open each to review the " <>
                "references before unpublishing.",
              referenced,
              n: referenced
            )

    nothing <> refs
  end

  defp taken_note(base, []), do: base

  defp taken_note(base, slugs) do
    String.trim_trailing(base, ".") <>
      ". " <>
      gettext(
        "%{count} not published: another project in this workspace already publishes %{urls}.",
        count: length(slugs),
        urls: Enum.map_join(slugs, ", ", &"/papers/#{&1}")
      )
  end

  @doc """
  Why the paper at `slug` was not published: another project owns its public
  URL. The desk's bulk summary says it (`Desk.BulkRun`).
  """
  @spec taken_reason(String.t()) :: String.t()
  def taken_reason(slug),
    do:
      gettext(
        "another project in this workspace already publishes %{url}, so it was not published",
        url: "/papers/#{slug}"
      )

  @doc """
  The single publish's flash (`Shared.do_action/3`, `Shared.Paper`): the words
  of `SlugOwner.message/1`, in the page's locale.
  """
  @spec publish_blocked(String.t()) :: String.t()
  def publish_blocked(slug),
    do: gettext("Publish blocked: %{reason}", reason: taken_message(slug))

  defp taken_message(slug),
    do:
      gettext(
        "Another project in this workspace already publishes a paper at /papers/%{slug}. " <>
          "Nothing was published. Use a different slug, or ask that project to unpublish its paper.",
        slug: slug
      )
end

defmodule Barkpark.Content.ListenActor do
  @moduledoc """
  The `actor` a listen frame carries: WHO made the mutation (#36047).

  One source, the one history uses: the `CallerContext` the write door built
  from `conn.assigns` (`CallerContext.actor_stamp/1`). Nothing a request body
  carries reaches it. A write with no caller (jobs, system writes) has no
  stamp, and its frame has no `actor` key at all.

  Labels follow version history (`Content.Broadcast.save_revision/6`,
  `Accounts.Privacy.redact_actor_labels/1`), with one rule on top: a
  signed-in user's frame carries kind and id only, never a name or an email
  (owner ruling #32 item 1 keeps user labels off the history trail at rest).
  A token frame carries the label its history row reads with: the owner's
  name for a member's app token, none for a service token.
  """

  import Ecto.Query

  alias Barkpark.Accounts.Privacy
  alias Barkpark.Content.{CallerContext, DraftId, Revision}
  alias Barkpark.Repo

  @type stamp :: %{
          actor_kind: String.t(),
          actor_id: binary() | nil,
          actor_label: String.t() | nil
        }

  @doc """
  The stamp a write's broadcast carries: `CallerContext.actor_stamp/1` with a
  user's label dropped, as `save_revision/6` stores it. nil without a caller.
  """
  @spec stamp(keyword()) :: stamp() | nil
  def stamp(opts) when is_list(opts) do
    case Keyword.get(opts, :caller_context) do
      %CallerContext{} = ctx -> ctx |> CallerContext.actor_stamp() |> drop_user_label()
      _ -> nil
    end
  end

  @doc """
  The stamp of a stored event, for the Last-Event-ID replay: read off the
  revision the same write saved (same document, rev and action). nil when that
  revision has no actor (a caller-less write) or is gone.
  """
  @spec for_event(map()) :: stamp() | nil
  def for_event(%{rev: rev, doc_id: doc_id, mutation: mutation})
      when is_binary(rev) and rev != "" and is_binary(doc_id) do
    from(r in Revision,
      where:
        r.rev == ^rev and r.doc_id == ^DraftId.published_id(doc_id) and
          r.action == ^mutation and not is_nil(r.actor_kind),
      order_by: [desc: r.inserted_at],
      limit: 1,
      select: %{actor_kind: r.actor_kind, actor_id: r.actor_id, actor_label: r.actor_label}
    )
    |> Repo.one()
    |> drop_user_label()
  end

  def for_event(_ev), do: nil

  @doc """
  The frame's `actor` object, `%{kind:, id:, label:}`, or nil for no stamp.
  `label` is resolved as the history API resolves it, and left out when there
  is none (always, for a user). Memoised per stream process.
  """
  @spec frame(stamp() | nil) :: map() | nil
  def frame(%{actor_kind: kind} = stamp) when is_binary(kind) do
    label = label(stamp)
    base = %{kind: kind, id: stamp.actor_id}
    if is_binary(label) and label != "", do: Map.put(base, :label, label), else: base
  end

  def frame(_none), do: nil

  defp label(%{actor_kind: "user"}), do: nil

  defp label(%{actor_kind: kind, actor_id: id} = stamp) do
    key = {__MODULE__, :label, kind, id, stamp.actor_label}

    case Process.get(key, :unset) do
      :unset ->
        [%{actor_label: label}] = Privacy.redact_actor_labels([stamp])
        Process.put(key, label)
        label

      label ->
        label
    end
  end

  defp drop_user_label(%{actor_kind: "user"} = stamp), do: %{stamp | actor_label: nil}
  defp drop_user_label(stamp), do: stamp
end

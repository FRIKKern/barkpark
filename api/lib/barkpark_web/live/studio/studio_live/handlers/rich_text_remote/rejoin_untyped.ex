defmodule BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.RejoinUntyped do
  @moduledoc """
  A Save over a rejoin hold of a top-level rich text A did not type in
  (task-07fd5760c3512580).

  A page that rejoined a new socket while another editor saved the field
  reports the old socket's digest, so its first post is held over the store
  (`TextConfirmed.rejoin_seen/4`), and the hold's view is what the page
  showed. A Save on a held field writes A's words (`UnderLock.top/4`). When
  A had typed nothing there, those words were the page's old draw: the Save
  wrote it over B's save, and the hold ended with no banner.

  `base/5` gives such a Save the value the page drew, when the post still
  draws as it: a value the store once held, whose digest the page reports.
  Read against it, the post changes nothing, the store's value stands, and
  the hold ends. A digest alone is not enough: the page also takes the
  digest of a held view drawn anew, A's unsaved words, which a Save writes.
  """

  alias Barkpark.Content.PortableText
  alias Barkpark.Content.Revisions
  alias BarkparkWeb.Components.Fields.CompositeField
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote
  alias BarkparkWeb.Studio.StudioLive.Handlers.TextConfirmed

  @doc """
  The stored value the page drew for `key` (`name`, its input) when the
  Save's post (`html`) still draws as it and the page reports its digest
  (`seen`, the raw `_bp_seen`); else `:typed`.
  """
  def base(socket, key, name, html, seen) when is_binary(html) and is_binary(seen) do
    with true <- MapSet.member?(socket.assigns[:editor_rt_rejoin] || MapSet.new(), name),
         ok when is_binary(ok) <- page_ok(seen, name),
         %{doc_id: id} when is_binary(id) <- socket.assigns[:editor_doc],
         type when is_binary(type) <- socket.assigns[:editor_type],
         value when not is_nil(value) <-
           socket
           |> stored(id, type, key)
           |> Enum.find(&(digest(&1) == ok and drawn_as?(html, &1))) do
      value
    else
      _ -> :typed
    end
  end

  def base(_socket, _key, _name, _html, _seen), do: :typed

  defp stored(socket, id, type, key),
    do:
      Revisions.revision_values(
        id,
        type,
        socket.assigns.dataset,
        key,
        ScopeHelpers.scope_opts(socket)
      )

  defp page_ok(seen, name) do
    key = TextConfirmed.key()

    case Jason.decode(seen) do
      {:ok, %{^key => %{} = oks}} -> Map.get(oks, name)
      _ -> nil
    end
  end

  # As `TextConfirmed` digests what the editor draws.
  defp digest(value) when is_binary(value), do: TextConfirmed.digest(value)

  defp digest(value) when is_list(value),
    do: TextConfirmed.digest(CompositeField.drawn_html(value))

  defp digest(_value), do: nil

  defp drawn_as?(html, value) when is_binary(value), do: html == value

  defp drawn_as?(html, value) when is_list(value),
    do: RichTextRemote.unchanged?(PortableText.from_html(html, value), value)

  defp drawn_as?(_html, _value), do: false
end

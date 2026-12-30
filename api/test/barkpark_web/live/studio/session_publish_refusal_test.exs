defmodule BarkparkWeb.Studio.SessionPublishRefusalTest do
  @moduledoc """
  A session publish or unpublish that is refused because the draft and the
  published session cannot be combined (`Content.SessionPublish`) shows its own
  words in Studio: what happened and how to go on. Not "Check your access", not
  "Action failed", and not as a plugin's veto.
  """
  use ExUnit.Case, async: true

  alias BarkparkWeb.Studio.PublishReview
  alias BarkparkWeb.Studio.StudioLive.Shared
  alias BarkparkWeb.Studio.StudioLive.Shared.BulkTally

  @refusal {:error, {:session_conflict, %{id: "s1", draft: "drafts.s1", reason: "log"}}}

  defp socket do
    %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        flash: %{},
        editor_doc: %{doc_id: "drafts.s1"},
        editor_type: "session"
      }
    }
  end

  defp assert_told(text) do
    assert text =~ "nothing was written"
    assert text =~ "bp session publish"
    assert text =~ "Older versions still show"
    refute text =~ "access"
    refute text =~ "plugin"
  end

  defp flash(socket), do: Phoenix.Flash.get(socket.assigns.flash, :error)

  # `:refused` marks what calls `PublishReview.refused/2`.
  @tag :refused
  test "the review that comes before a publish" do
    {:noreply, socket} = PublishReview.refused(socket(), @refusal)
    assert_told(flash(socket))
  end

  test "the publish and the unpublish of the open document" do
    for action <- ["Published", "Unpublished"] do
      {:noreply, socket} = Shared.do_action(socket(), fn _, _ -> @refusal end, action)
      assert_told(flash(socket))
    end
  end

  test "a bulk publish" do
    text = %BulkTally{} |> BulkTally.add(@refusal) |> BulkTally.flash(:publish, 1)
    assert text =~ "Published 0 of 1"
    assert text =~ "1 failed"
    assert_told(text)
  end

  @tag :refused
  test "another refusal of the review still points at access" do
    {:noreply, socket} = PublishReview.refused(socket(), {:error, :publish_not_permitted})
    assert flash(socket) =~ "Check your access"
  end
end

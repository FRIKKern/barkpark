defmodule BarkparkWeb.Studio.StudioLive.Shared.Paper.RefusedOps do
  @moduledoc false
  # The reply for a paper batch whose operations were read at the current
  # revision and refused (`Barkpark.PortableDoc.Patch`, "Errors"). The same
  # batch is refused every time, so the reply names the rule. The canvas host
  # (`PAPER_REFUSED_OPS` in bp-paper-editor-hooks.js) then drops the batch
  # instead of sending it again. Any other failure keeps the bare reply, which
  # the host retries unchanged.

  use Gettext, backend: BarkparkWeb.Gettext
  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView, only: [put_flash: 3]

  @codes [:block_not_found, :type_mismatch, :duplicate_id, :locked_block, :constraint]

  def notice do
    gettext("You can read and copy this paper. The settings for editing papers are missing here.")
  end

  # Use exactly the reader's tenant and global lookup. A failed read is not
  # evidence of absence, and other document types share the paper pane.
  def missing?(%Barkpark.Content.Document{type: "paper", dataset: dataset} = paper) do
    is_nil(Barkpark.Content.Papers.reader_schema(paper, "paper", dataset))
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] -> false
  end

  def missing?(_), do: false

  # Native edits and history use the server-held view. Hidden blocks can
  # produce the same view refusal, so check again only after that refusal.
  # A revision conflict is :precondition_failed, not a view refusal.
  def missing_view?({:view_refused, %{code: code}}, paper)
      when code in ["scope_unresolved", "precondition_failed"],
      do: missing?(paper)

  def missing_view?(_, _), do: false

  def warning do
    gettext(
      "Your changes were not saved. The settings for editing papers are missing here. Copy your text before you leave."
    )
  end

  def rejection(reason, paper) do
    if missing_view?(reason, paper),
      do: %{rejected: "paper_schema_missing", reason: warning()},
      else: rejection(reason)
  end

  def message(%{rejected: "paper_schema_missing", reason: message}, _), do: message
  def message(_, fallback), do: fallback

  @doc false
  def refuse(socket, flash, reason) do
    result =
      Map.merge(
        socket.assigns.last_paper_save_result,
        rejection(reason, socket.assigns[:paper_doc])
      )

    socket
    |> put_flash(:error, message(result, flash))
    |> assign(
      save_status: message(result, "Save failed"),
      last_paper_save_ok?: false,
      last_paper_save_result: result
    )
  end

  @doc false
  def rejection({code, _target, _op}) when code in @codes, do: rejected(code)
  # An id another run of the paper already holds.
  def rejection(:canvas_run_id_collision), do: rejected(:duplicate_id)
  def rejection(_reason), do: %{}

  defp rejected(code) do
    %{
      rejected: Atom.to_string(code),
      reason: gettext("This edit was not saved. Your text is still here.")
    }
  end
end

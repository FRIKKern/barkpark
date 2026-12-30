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

  @doc false
  def refuse(socket, flash, reason) do
    result = Map.merge(socket.assigns.last_paper_save_result, rejection(reason))

    socket
    |> put_flash(:error, flash)
    |> assign(
      save_status: "Save failed",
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

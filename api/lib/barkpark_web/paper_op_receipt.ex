defmodule BarkparkWeb.PaperOpReceipt do
  @moduledoc "The scoped receipt for paper edits and master insert, pin and detach."

  # Only the saved fingerprint is public. The original read is internal
  # replay metadata. A null view tells the client to pull again.
  def receipt_json(receipt) do
    %{
      slug: receipt.slug,
      opCount: receipt.op_count,
      rev: receipt.rev,
      blockIds: receipt.block_ids,
      bpmlView: receipt[:bpml_view]
    }
  end
end

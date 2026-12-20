defmodule BarkparkWeb.PaperOpReceipt do
  @moduledoc "The scoped receipt for paper edits and master insert, pin and detach."

  # A retry may replay a receipt stored before fingerprints were recorded.
  # Never pair its old revision with the view of a newer row.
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

defmodule BarkparkWeb.Studio.StudioLive.Shared.Paper.OpenEditor do
  @moduledoc false

  # The settings can go while someone writes. Their words may exist only in the
  # open editor, so it stays: when the same paper is set up again on this page, and
  # when a page connects again with unsent words or a refusal already shown. The
  # client's hint grants no write authority and supplies no text or revision; the
  # next save is refused as before. The caller checks who may resume.
  def keeps?(%{assigns: assigns}, paper) do
    key = "#{assigns.dataset}:paper:#{paper.doc_id}"
    attempt = assigns[:paper_canvas_resume_attempt] || %{}

    open? =
      assigns[:paper_schema_missing] == false and assigns[:paper_block_mode] == true and
        same_paper?(assigns[:paper_doc], paper)

    unsent? = attempt[:attempted?] == true and attempt[:key] == key

    open? or unsent? or assigns[:paper_refused_key] == key
  end

  defp same_paper?(%{} = open, paper) do
    Map.get(open, :doc_id) == paper.doc_id and
      Map.get(open, :workspace_id) == paper.workspace_id
  end

  defp same_paper?(_, _), do: false
end

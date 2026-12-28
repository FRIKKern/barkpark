defmodule BarkparkWeb.Studio.StudioLive.Shared.Paper.StoredRow do
  @moduledoc false

  alias Barkpark.Content
  alias BarkparkWeb.ScopeHelpers

  # The writes of a paper's description and labels store the whole content. They start from
  # the stored row of the same rev, and change only their own field. A row that has moved on
  # since is left to the rev fence.
  def of(socket, %{doc_id: slug, rev: rev} = paper) do
    case Content.get_paper(slug, socket.assigns.dataset, ScopeHelpers.scope_opts(socket)) do
      %{rev: ^rev} = stored -> stored
      _ -> paper
    end
  end
end

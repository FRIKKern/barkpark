defmodule BarkparkWeb.Studio.StudioLive.Shared.Paper.LabelRegistration do
  @moduledoc false

  alias Barkpark.Content
  alias Barkpark.Content.Writer

  def register(tag, dataset, opts) do
    Content.write_and_publish(tag, "tag", dataset, opts, fn ->
      Writer.build_document("tag", %{"doc_id" => tag, "title" => tag}, dataset, opts)
    end)
  end
end

defmodule Barkpark.Plugins.Capabilities.SearchSuggestCommands do
  @moduledoc false

  # The two type-ahead reads of document search. Kept out of capabilities.ex,
  # which is at its file-size baseline; `search.suggestions` moved here
  # unchanged when `search.suggest` arrived (#23007).

  import Barkpark.Plugins.Capabilities.CoreCommand

  # Query history: what people searched before.
  def suggestions do
    core_cmd(
      "search.suggestions",
      "search",
      "suggestions",
      "Typeahead suggestions for a document search box — recent/popular/nohits queries.",
      "GET",
      "/v1/data/search/:dataset/suggestions",
      "none",
      args: [
        arg("q", false, "string", "Partial query to filter suggestions (optional).")
      ],
      flags: [flag("limit", "int", "Max suggestions per bucket (default 8, max 20).")],
      writes: false,
      default_output: "table",
      scoped_prefix: "/w/:workspace_slug/p/:project_slug"
    )
  end

  # The documents: titles, contributor names and series that start with the
  # typed words (`BarkparkWeb.PrefixSuggestController`). Scoped only: the flat
  # /v1 tree is deprecated, and a site reads the scoped URL with its
  # public-read token.
  def suggest do
    core_cmd(
      "search.suggest",
      "search",
      "suggest",
      "Type-ahead: titles, contributor names and series that start with the typed words.",
      "GET",
      "/w/:workspace_slug/p/:project_slug/v1/data/suggest/:dataset",
      "none",
      args: [
        arg(
          "q",
          false,
          "string",
          "The typed prefix; missing, blank or no word of two letters answers []."
        )
      ],
      flags: [
        flag("fields", "string", "Comma list of title, contributor, series (default all)."),
        flag("limit", "int", "Max suggestions (default 8, max 20)."),
        flag("type", "string", "Keep to one document type."),
        flag("types", "string", "Comma list of document types.")
      ],
      writes: false,
      default_output: "table"
    )
  end
end

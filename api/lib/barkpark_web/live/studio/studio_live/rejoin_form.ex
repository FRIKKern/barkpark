defmodule BarkparkWeb.Studio.StudioLive.RejoinForm do
  @moduledoc """
  The form generation a page drew, kept across a socket rejoin
  (task-b656db94cc1dbd17).

  A widget's wrapper id carries the form generation once it is above 0
  (`FieldInputs`' `doc_wrap_id`), so a form the socket drew again (another
  editor's save, a paste) draws its widgets anew. A new socket starts at
  generation 0: after a rejoin the wrapper ids differed from the page's,
  LiveView put an editor drawn from the store in place of the page's, and
  the words typed while the socket was down were gone, with no banner.

  The page sends what its form shows on each join (`_bp_form`, from
  `#editor-form`'s `phx-value-_bp_doc` and `data-bp-form-gen`; bp-array-focus.js
  `BarkparkFormConnectParams`). A socket that mounted as a rejoin draws that
  generation for the document it loads, so the wrapper ids are the page's
  and it keeps its editors (`TextConfirmed` reads their next post). The
  page's value only picks wrapper ids: it is taken only for the document
  the socket loaded itself (`PostIdentity`), never to choose one.
  """

  import Phoenix.Component, only: [assign: 2]

  alias BarkparkWeb.Studio.OldPage
  alias BarkparkWeb.Studio.StudioLive.PostIdentity
  alias BarkparkWeb.Studio.StudioLive.Handlers.RowMounts

  @key "_bp_form"
  @max_gen 100_000

  @doc "The connect params key the page sends its form under."
  def key, do: @key

  @doc """
  The page's form from the connect params of a rejoin: `{doc, gen}`, with
  the page's row mounts as a third element when it sent any, or nil (a
  first join, no form, or a value that is not one). A page whose row rich
  text editors and text inputs were drawn under the keys of their rows and
  of the rows those sit in, a key rows share by its copy also in the desk's
  dialog, its inner item containers under the outer rows' keys, and its
  formatted language texts too (`ids: "languages"`, `RowMounts.ids_attr/1`)
  gives `{doc, gen, rows, :language_ids}`; one so drawn but those texts by
  their field alone (`ids: "items"`, drawn before task-3ac37cde7539502e) gives
  `{doc, gen, rows, :item_ids}`;
  one so drawn but its item containers under the outer indexes (`ids:
  "dialogs"`, before task-8fcca3149813ccb9) gives
  `{doc, gen, rows, :dialog_ids}`; one so drawn but the dialog's by index
  (`ids: "copies"`, before task-65892f12368a60c3) gives
  `{doc, gen, rows, :copy_ids}`; one so drawn but a key rows share by index
  (`ids: "paths"`, before task-11d684cdb7f6fdaa) gives
  `{doc, gen, rows, :path_ids}`; one drawn under their own row's key and the
  outer rows' indexes (`ids: "rows"`, before task-7955122ee0f2522c) gives
  `{doc, gen, rows, :key_ids}`; one whose rich text only was (`ids: "key"`,
  drawn before task-7fbf731712a3ab96) gives `{doc, gen, rows, :rt_key_ids}`.
  """
  def from_params(%{@key => %{"doc" => doc, "gen" => gen}} = params)
      when is_binary(doc) and byte_size(doc) <= 2048 and (is_binary(gen) or is_integer(gen)) do
    with true <- BarkparkWeb.Studio.DeskLive.rejoin?(params),
         {n, ""} when n >= 0 and n <= @max_gen <- Integer.parse(to_string(gen)) do
      # The row mounts its editors were drawn at (`RowMounts`), when sent.
      case {RowMounts.parse(params[@key]["rows"]), params[@key]["ids"]} do
        {rows, "languages"} -> {doc, n, rows, :language_ids}
        {rows, "items"} -> {doc, n, rows, :item_ids}
        {rows, "dialogs"} -> {doc, n, rows, :dialog_ids}
        {rows, "copies"} -> {doc, n, rows, :copy_ids}
        {rows, "paths"} -> {doc, n, rows, :path_ids}
        {rows, "rows"} -> {doc, n, rows, :key_ids}
        {rows, "key"} -> {doc, n, rows, :rt_key_ids}
        {rows, _} when map_size(rows) > 0 -> {doc, n, rows}
        _ -> {doc, n}
      end
    else
      _ -> nil
    end
  end

  def from_params(_params), do: nil

  @doc """
  At the rejoin's load: the page's generation, when the page's form was
  drawn for the document the socket loaded. Taken once.

  A page drawn before its row rich text editors took their rows' keys for
  ids (task-3b4ece996f6d66fe) sends no `ids`: this socket draws them by
  index as that page did (`editor_rt_index_ids`), so a deploy keeps the
  editors and what was typed while the socket was down. A load of the page
  anew draws them by key.

  A formatted language text from before it was named by its row keeps its name
  on a page that is stopped (`OldPage`), so its words stay there to be copied.
  Such an editor does not say which row it was drawn in, so a page that saves
  draws it anew.
  """
  def loaded(socket) do
    page = socket.assigns[:editor_rejoin_form]
    socket = socket |> joined_again() |> load(page)
    assign(socket, editor_field_language_ids: OldPage.here?() and former?(page, socket))
  end

  # What somebody else saved while the page was away is not counted in its editors
  # (`LanguageRows.place/5`), for as long as this socket lives.
  defp joined_again(%{assigns: assigns} = socket),
    do:
      assign(socket,
        editor_joined_again:
          assigns[:editor_joined_again] == true or is_tuple(assigns[:editor_rejoin_form])
      )

  defp former?({_doc, _gen, _rows, :language_ids}, _socket), do: false
  defp former?(page, socket), do: is_tuple(page) and elem(page, 0) == PostIdentity.of(socket)

  defp load(socket, page) do
    socket =
      assign(socket,
        editor_rejoin_form: nil,
        editor_rt_index_ids: false,
        editor_row_index_ids: false,
        editor_outer_index_ids: false,
        editor_shared_index_ids: false,
        editor_dialog_index_ids: false,
        editor_item_index_ids: false
      )

    case page do
      {doc, gen} when is_binary(doc) ->
        if doc == PostIdentity.of(socket),
          do:
            assign(socket,
              editor_form_gen: gen,
              editor_rt_index_ids: true,
              editor_dialog_index_ids: true,
              editor_item_index_ids: true
            ),
          else: socket

      {doc, gen, rows} when is_binary(doc) ->
        if doc == PostIdentity.of(socket),
          do:
            assign(socket,
              editor_form_gen: gen,
              editor_row_mounts: rows,
              editor_rt_index_ids: true,
              editor_dialog_index_ids: true,
              editor_item_index_ids: true
            ),
          else: socket

      # Its row rich text by key, its row text inputs by index
      # (task-7fbf731712a3ab96): drawn so again.
      {doc, gen, rows, :rt_key_ids} when is_binary(doc) ->
        if doc == PostIdentity.of(socket),
          do:
            assign(socket,
              editor_form_gen: gen,
              editor_row_mounts: rows,
              editor_row_index_ids: true,
              editor_outer_index_ids: true,
              editor_shared_index_ids: true,
              editor_dialog_index_ids: true,
              editor_item_index_ids: true
            ),
          else: socket

      # Its rows by key, the rows they sit in by index (task-7955122ee0f2522c):
      # drawn so again.
      {doc, gen, rows, :key_ids} when is_binary(doc) ->
        if doc == PostIdentity.of(socket),
          do:
            assign(socket,
              editor_form_gen: gen,
              editor_row_mounts: rows,
              editor_outer_index_ids: true,
              editor_shared_index_ids: true,
              editor_dialog_index_ids: true,
              editor_item_index_ids: true
            ),
          else: socket

      # Its rows by key, a key rows share by index (task-11d684cdb7f6fdaa):
      # drawn so again.
      {doc, gen, rows, :path_ids} when is_binary(doc) ->
        if doc == PostIdentity.of(socket),
          do:
            assign(socket,
              editor_form_gen: gen,
              editor_row_mounts: rows,
              editor_shared_index_ids: true,
              editor_dialog_index_ids: true,
              editor_item_index_ids: true
            ),
          else: socket

      # Its rows by their copy, the desk's dialog by index
      # (task-65892f12368a60c3): drawn so again.
      {doc, gen, rows, :copy_ids} when is_binary(doc) ->
        if doc == PostIdentity.of(socket),
          do:
            assign(socket,
              editor_form_gen: gen,
              editor_row_mounts: rows,
              editor_dialog_index_ids: true,
              editor_item_index_ids: true
            ),
          else: socket

      # Its item containers under the outer indexes (task-8fcca3149813ccb9):
      # drawn so again.
      {doc, gen, rows, :dialog_ids} when is_binary(doc) ->
        if doc == PostIdentity.of(socket),
          do:
            assign(socket,
              editor_form_gen: gen,
              editor_row_mounts: rows,
              editor_item_index_ids: true
            ),
          else: socket

      {doc, gen, rows, ids} when is_binary(doc) and ids in [:item_ids, :language_ids] ->
        if doc == PostIdentity.of(socket),
          do: assign(socket, editor_form_gen: gen, editor_row_mounts: rows),
          else: socket

      _ ->
        socket
    end
  end

  @doc "Dropped without being taken (a load that is not the rejoin's)."
  def forget(socket),
    do:
      assign(joined_again(socket),
        editor_rejoin_form: nil,
        editor_rt_index_ids: false,
        editor_row_index_ids: false,
        editor_outer_index_ids: false,
        editor_shared_index_ids: false,
        editor_dialog_index_ids: false,
        editor_item_index_ids: false,
        editor_field_language_ids: false
      )
end

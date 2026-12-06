defmodule Barkpark.Plugins.Barkifact.Pages do
  @moduledoc """
  Pages: create, publish (with `ifRev`), read, list, versions, rollback and
  the human-only delete.

  Every function takes `scope`, the keyword list `ScopeHelpers.scope_opts/1`
  builds from a request or a LiveView (`workspace_id`, `project_id`,
  `caller_context`). Reads go through core with that scope, so the
  `owner_scoped` row ACL decides who sees a page: its owner, and workspace
  owners and admins. Anyone else gets `{:error, :not_found}`, the same answer
  as for a page that does not exist.

  A page is ONE published document (no draft). A publish is one
  `createOrReplace` with `publish: true` through the mutate door, inside
  `Guard.as_plugin/1`: one row write and one revision, checked against the
  caller's `ifRev`. The version list is that document's revisions.
  """

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Plugins.Barkifact.{Files, Guard}

  @type_name "barkifact"
  @dataset "production"
  @id_re ~r/\A[a-z2-7]{22}\z/
  @max_pages_per_owner 500
  @max_pages_per_workspace 5_000
  @max_title 200
  @max_description 1_000
  @max_note 500

  def dataset, do: @dataset

  @doc "A fresh page id: 22 lower-case base32 characters (110 bits), safe as a DNS label."
  def new_id do
    14
    |> :crypto.strong_rand_bytes()
    |> Base.encode32(case: :lower, padding: false)
    |> binary_part(0, 22)
  end

  @doc "True for a well-formed page id."
  def valid_id?(id), do: is_binary(id) and Regex.match?(@id_re, id)

  # ── Reads ───────────────────────────────────────────────────────────────

  @doc "The page document, if this caller may see it."
  @spec get(keyword(), String.t()) :: {:ok, map()} | {:error, :not_found}
  def get(scope, id) do
    with true <- reader?(scope),
         true <- valid_id?(id),
         {:ok, doc} <- Content.get_document(id, @type_name, @dataset, scope),
         true <- is_binary(doc.owner_id) do
      {:ok, doc}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc "This caller's pages (an admin sees every page in the workspace), newest first."
  def list(scope, opts \\ []) do
    if reader?(scope), do: do_list(scope, opts), else: []
  end

  defp do_list(scope, opts) do
    limit = opts |> Keyword.get(:limit, 50) |> min(200) |> max(1)
    offset = opts |> Keyword.get(:offset, 0) |> max(0)

    @type_name
    |> Content.list_documents(
      @dataset,
      scope ++ [limit: limit, offset: offset, order: :updated_at_desc]
    )
    |> Enum.filter(&is_binary(&1.owner_id))
  end

  @doc "The page's versions, newest first: one entry per publish or rollback."
  def versions(scope, id) do
    with {:ok, doc} <- get(scope, id) do
      revs =
        id
        |> Content.list_revisions(@type_name, @dataset, scope ++ [limit: 200])
        |> Enum.filter(&(is_binary(&1.rev) and is_map(&1.content)))
        |> Enum.uniq_by(& &1.rev)
        |> Enum.map(fn r ->
          %{
            rev: r.rev,
            version: r.content["version"],
            note: r.content["note"],
            files: length(r.content["files"] || []),
            at: r.inserted_at,
            current: r.rev == doc.rev
          }
        end)

      {:ok, revs}
    end
  end

  @doc "The content map a page held at `rev` (nil = its current version)."
  def content_at(scope, id, rev \\ nil) do
    with {:ok, doc} <- get(scope, id) do
      cond do
        rev in [nil, ""] or rev == doc.rev ->
          {:ok, doc, doc.content}

        true ->
          case Content.get_revision_by_rev(rev, @dataset, scope) do
            {:ok, %{doc_id: ^id, type: @type_name, content: %{} = content}} -> {:ok, doc, content}
            _ -> {:error, :not_found}
          end
      end
    end
  end

  @doc "One file of a page (at a version), as `%{path, content_type, bytes}`."
  def read_file(scope, id, path, rev \\ nil) do
    with {:ok, doc, content} <- content_at(scope, id, rev),
         %{} = entry <- Enum.find(content["files"] || [], &(&1["path"] == path)),
         {:ok, bytes} <- Files.read(doc.workspace_id, entry) do
      {:ok, %{path: path, content_type: entry["contentType"], bytes: bytes, doc: doc}}
    else
      {:error, :not_found} -> {:error, :not_found}
      nil -> {:error, :not_found}
      {:error, _} -> {:error, :not_found}
    end
  end

  # ── Writes ──────────────────────────────────────────────────────────────

  @doc """
  Create a page. The owner is the person behind the request: a user, or the
  user who owns the token. A token with no owner (a service token) can't
  create one, because its page would belong to nobody, and an unowned row of
  an owner-scoped type is visible to every member.
  """
  def create(scope, params) when is_map(params) do
    with {:ok, user_id} <- person(scope),
         :ok <- under_page_cap(scope),
         {:ok, meta} <- meta(params, %{}),
         {:ok, incoming} <- Files.decode(params),
         {:ok, files} <- Files.apply(workspace_id!(scope), [], incoming) do
      id = new_id()
      write(scope, id, nil, Map.merge(meta, %{"files" => files, "version" => 1}), user_id)
    end
  end

  @doc "Publish a new version over the one the caller read (`if_rev`, required)."
  def publish(scope, id, if_rev, params) when is_map(params) do
    with {:ok, _user_id} <- person(scope),
         :ok <- require_rev(if_rev),
         {:ok, doc} <- get(scope, id),
         :ok <- same_rev(doc, if_rev),
         {:ok, meta} <- meta(params, doc.content),
         {:ok, incoming} <- Files.decode(params),
         {:ok, files} <- Files.apply(doc.workspace_id, doc.content["files"] || [], incoming) do
      version = (doc.content["version"] || 1) + 1

      write(
        scope,
        id,
        if_rev,
        Map.merge(meta, %{"files" => files, "version" => version}),
        doc.owner_id
      )
    end
  end

  @doc "Republish an old version's files and metadata as a new version."
  def rollback(scope, id, to_rev, if_rev) do
    with {:ok, _user_id} <- person(scope),
         :ok <- require_rev(if_rev),
         {:ok, doc, old} <- content_at(scope, id, to_rev),
         :ok <- same_rev(doc, if_rev),
         files = Files.sanitize_manifest(old["files"]),
         :ok <- has_entry(files) do
      version = (doc.content["version"] || 1) + 1

      content =
        old
        |> Map.take(~w(pageTitle description icon contract access))
        |> Map.merge(%{
          "files" => files,
          "version" => version,
          "note" => "Rolled back to v#{old["version"] || "?"}"
        })

      write(scope, id, if_rev, content, doc.owner_id)
    end
  end

  defp has_entry(files) do
    if Enum.any?(files, &(&1["path"] == Files.entry_path())),
      do: :ok,
      else: {:error, {:invalid, "that version has no index.html to bring back"}}
  end

  @doc """
  Delete a page. The ONE delete door, called only by the Studio pane after a
  signed-in person typed the page id (`Web.PaneLive`); the API and the CLI
  only file a request. Runs inside `Guard.as_plugin/1`, the only way past the
  `before_delete` hook.
  """
  def delete(scope, id, typed_id) do
    with {:ok, %CallerContext{principal_type: :user}} <- {:ok, scope[:caller_context]},
         true <- typed_id == id || {:error, :confirmation_mismatch},
         {:ok, _doc} <- get(scope, id) do
      Guard.as_plugin(fn ->
        Content.delete_document(id, @type_name, @dataset, scope ++ [source: :studio])
      end)
    else
      {:ok, _} -> {:error, :needs_human}
      {:error, _} = err -> err
      false -> {:error, :confirmation_mismatch}
    end
  end

  # The owner is ALWAYS named explicitly. Core forces a non-admin's own id
  # onto an owner-scoped write, but honours an admin's explicit `owner_id` and
  # stamps NOTHING for an admin who names none: a workspace admin's page would
  # then be an unowned row, which the row ACL shows to every member. So a
  # create names the person publishing, and every later version names the
  # page's existing owner (an admin's edit never takes a page over).
  defp write(scope, id, if_rev, content, owner_id) when is_binary(owner_id) do
    attrs =
      %{
        "_id" => id,
        "_type" => @type_name,
        "title" => "Barkifact page",
        "owner_id" => owner_id,
        "content" => content
      }
      |> then(fn a -> if is_binary(if_rev), do: Map.put(a, "ifRevisionID", if_rev), else: a end)

    # `barkifact_if_rev` rides into the publish transaction, where the
    # `Guard.same_rev_in_transaction/4` fence compares it with the LOCKED row:
    # the mutate door's own ifRevisionID check runs before the lock, so two
    # publishes over the same rev could otherwise both land.
    opts = scope ++ [source: :api, user_id: user_id(scope), barkifact_if_rev: if_rev]

    Guard.as_plugin(fn ->
      case Content.apply_mutations(
             [%{"createOrReplace" => attrs, "publish" => true}],
             @dataset,
             opts
           ) do
        {:ok, _} -> get(scope, id)
        {:error, {:rev_mismatch, %{actual: actual}}} -> {:error, {:rev_mismatch, actual}}
        {:error, _} = err -> err
      end
    end)
  end

  # ── Checks ──────────────────────────────────────────────────────────────

  # Who may read pages at all: a person (a user, or a token that belongs to
  # one; an admin person sees every page of the workspace). A service token,
  # even an admin one, has no person behind it and would see every owner's
  # pages through the row ACL's see-all arm, so it reads none.
  defp reader?(scope) do
    case scope[:caller_context] do
      %CallerContext{user_id: uid} when is_binary(uid) -> true
      _ -> false
    end
  end

  defp person(scope) do
    case scope[:caller_context] do
      %CallerContext{user_id: uid} when is_binary(uid) -> {:ok, uid}
      _ -> {:error, :needs_person}
    end
  end

  defp user_id(scope) do
    case scope[:caller_context] do
      %CallerContext{user_id: uid} -> uid
      _ -> nil
    end
  end

  defp workspace_id!(scope), do: Keyword.fetch!(scope, :workspace_id)

  defp require_rev(rev) when is_binary(rev) and rev != "", do: :ok
  defp require_rev(_), do: {:error, :rev_required}

  defp same_rev(%{rev: rev}, rev), do: :ok
  defp same_rev(%{rev: actual}, _), do: {:error, {:rev_mismatch, actual}}

  # Two caps: per owner (counted through the caller's own row ACL, which for
  # a person is their pages) and per workspace (counted as an internal admin).
  defp under_page_cap(scope) do
    ws_scope =
      scope
      |> Keyword.take([:workspace_id])
      |> Keyword.put(:caller_context, %CallerContext{principal_type: :api_token, is_admin: true})

    mine = Content.count_documents(@type_name, @dataset, scope)

    cond do
      Content.count_documents(@type_name, @dataset, ws_scope) >= @max_pages_per_workspace ->
        {:error,
         {:invalid, "this workspace has #{@max_pages_per_workspace} pages; delete some first"}}

      mine >= @max_pages_per_owner and not admin?(scope) ->
        {:error, {:invalid, "you have #{@max_pages_per_owner} pages; delete one first"}}

      true ->
        :ok
    end
  end

  defp admin?(scope), do: match?(%CallerContext{is_admin: true}, scope[:caller_context])

  # Title, description, icon and note: plain text, capped. They are rendered
  # only as escaped text in Studio, never as HTML.
  defp meta(params, previous) do
    title = Map.get(params, "title", previous["pageTitle"])
    description = Map.get(params, "description", previous["description"])
    icon = Map.get(params, "icon", previous["icon"])
    note = Map.get(params, "note")

    cond do
      not (is_binary(title) and String.trim(title) != "") ->
        {:error, {:invalid, "a page needs a title"}}

      String.length(title) > @max_title ->
        {:error, {:invalid, "title is over #{@max_title} characters"}}

      not (is_nil(description) or
               (is_binary(description) and String.length(description) <= @max_description)) ->
        {:error, {:invalid, "description must be text of at most #{@max_description} characters"}}

      not (is_nil(icon) or (is_binary(icon) and String.length(icon) <= 32)) ->
        {:error, {:invalid, "icon must be one short word"}}

      not (is_nil(note) or (is_binary(note) and String.length(note) <= @max_note)) ->
        {:error, {:invalid, "note must be text of at most #{@max_note} characters"}}

      true ->
        {:ok,
         %{
           "pageTitle" => String.trim(title),
           "description" => description,
           "icon" => icon,
           "note" => note,
           "access" => "private",
           "contract" => "p1"
         }}
    end
  end
end

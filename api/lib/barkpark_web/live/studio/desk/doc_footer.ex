defmodule BarkparkWeb.Studio.Desk.DocFooter do
  @moduledoc """
  The edit pane's footer, as the TanStack Studio draws it (`DocumentPane.tsx`
  `.doc-footer`, `styles.css` `.doc-footer`, `.publish`): what happened last
  on the left, then a Publish button and the "…" on the right.

  - The left is a button named by its words, with TanStack's class names
    (`.save-state`, `.save-state-text`). As Sanity's, it opens the History
    inspector on Review changes (`review`, a patch); with no words it is
    disabled.
  - The left says "Saved" for about 3 s after this tab's own save lands
    (`JustSaved`, TanStack's `justSaved`), then "Edited 5m ago" while there
    are edits not yet published,
    "Last published 2h ago" when there are none, and the save's own words
    when a save went wrong ("Save failed", "Updated by another user"). A
    refused save names its field or its reason (`RefusedSave.status/1`).
    A save that did not land (the pane's `data-desk-save` "Save failed" or
    "Save cancelled") draws those words in TanStack's caution tone
    (`.save-state[data-state=refused]`: `--warn-fg`, 500), and so does
    "Updated by another user" over edits not saved here (keyed by the
    pane's `data-desk-conflict`, not the words: TanStack's clash, said in its
    footer as `refused`). Taken in by a form
    with nothing unsaved it keeps the footer's own colour, as do "Edited" and
    "Last published".
  - Publish sends the Studio's own `publish` event. It is greyed out when
    there is nothing to publish (the Studio offers no Publish then), as
    TanStack's is, and while a validation error blocks it (`blocked`,
    `ValidationPanel`). As TanStack's `publishTip`, a tooltip on hover says
    why, in Sanity's words: the errors, or with nothing to publish when it
    was published ("Published 5m ago") or "No unpublished changes". The
    tip is the wrapper's (`span.publish-tip`, `data-tip`, drawn by
    bp-desk.js's tip layer): a disabled button takes no pointer of its own.
    TanStack's tip over an enabled Publish names its shortcut, which the
    desk does not have, so it has none. A pressed button goes grey, so the focus moves to the "…"
    beside it, as TanStack's does. Found by its id as an attribute: a pane
    id (`desk-pane-2-doc:post;x`) is no CSS id selector.

  - In the published perspective (`?perspective=published`,
    `Panes.perspective/1`) the button is Unpublish, red, as TanStack's
    `PublishedFooter`. It sends the Studio's own `unpublish` event, which
    opens the desk's dialog (`UnpublishDialog`): nothing is unpublished
    until that dialog is confirmed. It is greyed out, and says "Not
    published", when no published version exists. Over a draft it stays
    offered, as TanStack's: an unpublish keeps an existing draft as it is
    (`Content.Lifecycle.unpublish_document`, draft wins). Its words are a
    `role="status"`, not a button, and a singleton has no Unpublish.

  The words are drawn when the pane renders, so "5m ago" moves on with the
  next change, not with the clock.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Content
  alias BarkparkWeb.Studio.Desk.JustSaved
  alias BarkparkWeb.Studio.StudioLive.Handlers.Lifecycle
  alias BarkparkWeb.Studio.StudioLive.RefusedSave
  alias Phoenix.LiveView.JS

  # The save's words worth showing over the time: a save that did not land.
  @problems ["Save failed", "Save cancelled", "Read-only", "Updated by another user"]

  attr :id, :string, required: true
  attr :status, :string, required: true

  attr :publish, :map,
    default: nil,
    doc: "the menu's Publish item, nil when there is nothing to publish"

  attr :menu_button, :string, required: true, doc: "the id of the \"…\" button beside it"

  attr :perspective, :atom,
    default: :drafts,
    values: [:drafts, :published],
    doc: "`:published` draws Unpublish in Publish's place"

  attr :published?, :boolean,
    default: false,
    doc: "whether a published version exists; Unpublish is greyed out without one"

  attr :blocked, :integer,
    default: 0,
    doc: "how many validation errors the document has; Publish is greyed out over any"

  attr :review, :string,
    default: nil,
    doc: "the path that opens History on Review changes; nil leaves the words a disabled button"

  attr :seen_at, :any,
    default: nil,
    doc: "when the document this tab holds last changed (`seen_at/1`), for Publish's tip"

  attr :unpublish?, :boolean,
    default: true,
    doc: "false for a singleton, which is never unpublished: the footer has only its words"

  @doc "The left's words and the Publish button, or Unpublish in the published perspective."
  def bar(%{perspective: :published} = assigns) do
    ~H"""
    <%!-- TanStack's `PublishedFooter`: its words are a status, not a button
          (`PublishedView.status/2`: "Last published …", "Unpublished …"). --%>
    <div class="dk-footer-status doc-footer-status" data-desk-footer-status>
      <span class="save-state" role="status"><span class="save-state-text">{@status}</span></span>
    </div>
    <%!-- TanStack's `button.publish.danger`, named "Unpublish". The dialog it
          opens gives the focus back to it on Cancel (`ModalFocus`). --%>
    <style>
      .dk .dk-publish.danger:not(:disabled) { background: var(--bark-base-danger-soft); color: var(--bark-base-danger-text); box-shadow: inset 0 0 0 1px var(--bark-base-input); }
      .dk .dk-publish.danger:not(:disabled):hover { background: var(--bark-base-danger-soft-hover); }
    </style>
    <button
      :if={@unpublish?}
      type="button"
      id={"#{@id}-unpublish"}
      class="dk-publish publish danger"
      disabled={!@published?}
      title={!@published? && gettext("Not published")}
      phx-click="unpublish"
      data-desk-unpublish
    >
      <BarkparkWeb.Icons.desk_icon name="unpublish" size={21} />
      {gettext("Unpublish")}
    </button>
    """
  end

  def bar(assigns) do
    ~H"""
    <.words status={@status} review={@review} />
    <%!-- TanStack's `span.publish-tip` (`DocumentPane.tsx`): blocked by an
          error, Sanity's tooltip on hover says why. The desk's tip layer
          (bp-desk.js, `data-tip`) draws it: a disabled button takes no
          pointer of its own, so the tip is the wrapper's. --%>
    <style>
      .dk .publish-tip { display: inline-flex; }
    </style>
    <span class="publish-tip" data-tip={publish_tip(@publish, @blocked, @published?, @seen_at)}>
      <button
        type="button"
        id={"#{@id}-publish"}
        class="dk-publish"
        disabled={is_nil(@publish) or @blocked > 0}
        phx-click={JS.push("publish") |> JS.focus(to: ~s([id="#{@menu_button}"]))}
        data-desk-publish
      >
        <BarkparkWeb.Icons.desk_icon name="publish" size={21} />
        {(@publish && @publish.label) || gettext("Publish")}
      </button>
    </span>
    """
  end

  attr :status, :string, required: true
  attr :review, :string, default: nil

  defp words(assigns) do
    ~H"""
    <%!-- The TanStack Studio's names (`DocumentPane.tsx` `.save-state-btn`,
          `.save-state`, `.save-state-text`): a button named by its words,
          which opens History on Review changes. --%>
    <button
      type="button"
      class="dk-footer-status save-state-btn"
      data-desk-footer-status
      aria-label={@status != "" && @status}
      disabled={@status == "" or is_nil(@review)}
      phx-click={@review && @status != "" && JS.patch(@review)}
    >
      <span class="save-state"><span class="save-state-text">{@status}</span></span>
    </button>
    """
  end

  @doc """
  The footer's words for the open document. The time is the newest stored
  version this tab has seen (`Lifecycle.seen_doc/1`): its own row, or
  another editor's save taken in since, as TanStack's DocFooter counts from
  the document it holds (task-762917dbb9ef6000). `editor_doc` alone stays
  this tab's own row, so after another editor's save the footer counted from
  when this page opened the document.
  """
  @spec status(map(), DateTime.t()) :: String.t()
  def status(assigns, now \\ DateTime.utc_now()) do
    doc = Lifecycle.seen_doc(assigns) || %{}
    at = Map.get(doc, :updated_at)

    cond do
      RefusedSave.token(assigns) in @problems ->
        BarkparkWeb.Studio.SaveStatus.label(RefusedSave.status(assigns))

      not match?(%DateTime{}, at) ->
        ""

      # For about 3 s after this tab's own save lands (`JustSaved`), as
      # TanStack's `justSaved` (task-6b336810643b1a70).
      assigns[:editor_is_draft] == true and JustSaved.now?(assigns) ->
        gettext("Saved")

      assigns[:editor_is_draft] == true or draft_row?(doc) ->
        gettext("Edited %{ago}", ago: ago(at, now))

      Map.get(doc, :status) == "published" ->
        gettext("Last published %{ago}", ago: ago(at, now))

      true ->
        ""
    end
  end

  # `editor_is_draft` is of this tab's own row: another editor's save that
  # creates the draft does not set it (task-587080a7cb3415ad).
  defp draft_row?(%{doc_id: id}) when is_binary(id), do: Content.draft?(id)
  defp draft_row?(_doc), do: false

  @doc "When the document this tab holds last changed: the footer's time (`status/2`)."
  def seen_at(assigns), do: Map.get(Lifecycle.seen_doc(assigns) || %{}, :updated_at)

  @doc """
  Publish's tooltip, as TanStack's `publishTip` (`DocumentPane.tsx`): the
  errors that block it; with nothing to publish, when it was published, or
  that nothing waits. Nil over an enabled Publish: TanStack's names a
  shortcut the desk does not have.
  """
  def publish_tip(publish, blocked, published?, at, now \\ DateTime.utc_now())

  def publish_tip(_publish, blocked, _published?, _at, _now) when blocked > 0,
    do:
      gettext(
        "There are validation errors that need to be fixed before this document can be published"
      )

  def publish_tip(nil, _blocked, true, %DateTime{} = at, now),
    do: gettext("Published %{ago}", ago: ago(at, now))

  def publish_tip(nil, _blocked, _published?, _at, _now), do: gettext("No unpublished changes")
  def publish_tip(_publish, _blocked, _published?, _at, _now), do: nil

  @doc "How long ago `at` was, in the words the footer and the list rows use (\"5m ago\")."
  def ago(%DateTime{} = at, now) do
    secs = max(DateTime.diff(now, at, :second), 0)

    cond do
      secs < 60 -> gettext("just now")
      secs < 3_600 -> gettext("%{n}m ago", n: div(secs, 60))
      secs < 86_400 -> gettext("%{n}h ago", n: div(secs, 3_600))
      secs < 2_592_000 -> gettext("%{n}d ago", n: div(secs, 86_400))
      true -> gettext("%{n}mo ago", n: div(secs, 2_592_000))
    end
  end
end

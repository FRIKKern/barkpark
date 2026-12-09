defmodule BarkparkWeb.Studio.Desk.TaskCreateForm do
  @moduledoc """
  The desk Tasks sidebar's create form (`Desk.TasksPanel`), as the TanStack
  Studio's `TaskCreate.tsx`: a title, a description, and "Create Task" or
  "Discard". `Desk.TaskCreate` files it.

  Barkpark's publish wall asks a task for more than TanStack's form does: a
  description and at least one weighted tag that names a registered tag. So
  the form carries two tag rows (a tag from the dataset's registered tags, its
  strength, and why), the second one optional. The publish wall validates
  typed tags against the full registry. Refusals appear above the buttons.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  @rows 2

  attr :token, :string, required: true
  attr :tags, :list, required: true, doc: "registered tag suggestions"
  attr :error, :string, default: nil
  attr :myself, :any, required: true

  def form(assigns) do
    assigns = assign(assigns, :rows, Enum.to_list(0..(@rows - 1)))

    ~H"""
    <header class="tasks-head"><h2>{gettext("Create new task")}</h2></header>
    <form
      id="dk-task-create"
      class="tasks-body task-form task-create"
      phx-submit="create"
      phx-target={@myself}
    >
      <input type="hidden" name="form_token" value={@token} />
      <input
        type="text"
        name="task[title]"
        class="task-title-input"
        aria-label={gettext("Task title")}
        placeholder={gettext("Task title")}
        autocomplete="off"
        phx-mounted={Phoenix.LiveView.JS.focus()}
      />
      <textarea
        name="task[description]"
        class="task-description-input"
        rows="4"
        aria-label={gettext("Add description")}
        placeholder={gettext("Add description")}
      ></textarea>
      <fieldset class="task-tags">
        <legend>{gettext("Tags")}</legend>
        <datalist id="dk-task-tag-suggestions">
          <option :for={tag <- @tags} value={tag}></option>
        </datalist>
        <div :for={i <- @rows} class="task-tag-row">
          <input
            type="text"
            name={"task[tags][#{i}][tag]"}
            list="dk-task-tag-suggestions"
            aria-label={gettext("Tag")}
            placeholder={gettext("Choose a tag")}
            autocomplete="off"
          />
          <input
            type="number"
            name={"task[tags][#{i}][strength]"}
            min="1"
            max="100"
            value={if i == 0, do: "50", else: ""}
            aria-label={gettext("Strength")}
          />
          <input
            type="text"
            class="task-tag-rationale"
            name={"task[tags][#{i}][rationale]"}
            aria-label={gettext("Why this tag")}
            placeholder={gettext("Why this tag")}
            autocomplete="off"
          />
        </div>
      </fieldset>
      <p :if={@error} class="task-create-error" role="alert">{@error}</p>
      <div class="task-create-actions">
        <button type="button" class="btn-text" phx-click="discard" phx-target={@myself}>
          {gettext("Discard")}
        </button>
        <button type="submit" class="btn-primary">{gettext("Create Task")}</button>
      </div>
    </form>
    """
  end
end

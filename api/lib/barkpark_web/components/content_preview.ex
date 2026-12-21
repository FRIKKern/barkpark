defmodule BarkparkWeb.Components.ContentPreview do
  @moduledoc """
  Side-pane content preview. Doc-type-agnostic (Goal `barkpark-G1`, task s3):
  it receives pre-rendered iodata from the parent LiveView and dumps it into a
  `<pre>`. The parent obtains the iodata via
  `Barkpark.Plugins.Registry.collect_content_renderer/3`, which walks the
  registered plugins first-wins; with no plugin claiming the type the parent
  gets `:none` and never mounts this component.

  It was `BarkparkWeb.Components.OnixPreview` (step 2.2c moved the name out of
  core; the ONIX-only shim went to `Barkpark.Plugins.OnixEdit.Web.OnixPreview`).
  The `bp-onix-preview*` classes and the `onix-preview` test id stay, because
  stylesheets and browser selectors use them.

  Pure server-render — no JS, no syntax highlighting.

  Render contract (`content_preview/1`):

    * `:rendered` — pre-rendered iodata from the winning plugin
                     renderer. The component renders the `<pre>`
                     wrapper. Required.
    * `:type`     — doc-type discriminator (passed through to the
                     `data-bp-type` attr for test selectors). Required.
    * `:title`    — header text shown in the preview pane. Defaults
                     to `"Preview"`.
  """

  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  attr :rendered, :any,
    required: true,
    doc: "pre-rendered iodata from Plugins.Registry.collect_content_renderer/3"

  attr :type, :string, required: true, doc: "doc type discriminator (data-bp-type attr)"
  attr :title, :string, default: nil

  def content_preview(assigns) do
    binary = if assigns.rendered, do: IO.iodata_to_binary(assigns.rendered), else: nil
    assigns = assign(assigns, :binary, binary)

    ~H"""
    <aside class="bp-onix-preview" data-test-id="onix-preview" data-bp-type={@type}>
      <header class="bp-onix-preview-header">
        <span class="bp-onix-preview-title"><%= @title || gettext("Preview") %></span>
        <span :if={@binary} class="bp-onix-preview-meta">
          <%= ngettext("1 byte", "%{count} bytes", byte_size(@binary)) %>
        </span>
      </header>
      <pre :if={@binary} class="bp-onix-preview-body"><code><%= @binary %></code></pre>
      <div :if={!@binary} class="bp-onix-preview-empty">
        <%= gettext("Start editing to see preview") %>
      </div>
    </aside>
    """
  end
end

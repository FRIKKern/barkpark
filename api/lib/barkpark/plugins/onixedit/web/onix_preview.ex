defmodule Barkpark.Plugins.OnixEdit.Web.OnixPreview do
  @moduledoc """
  The ONIX 3.0 preview pane's original shape: `xml` / `error` assigns, the
  "ONIX 3.0 preview" header and the "Start editing to see ONIX" empty state.

  Studio renders `BarkparkWeb.Components.ContentPreview.content_preview/1`
  with OnixEdit's `content_renderer/3` output; this shim is OnixEdit's own and
  lives here so core names no plugin (step 2.2c). Its test pins the classes,
  test id, error badge and empty state.
  """

  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  attr :doc, :map, required: true, doc: "the current document content (raw map)"
  attr :type, :string, required: true
  attr :error, :any, default: nil, doc: "validation/export error if any"
  attr :xml, :string, default: nil, doc: "pre-rendered XML; component renders the <pre>"

  def onix_preview(assigns) do
    ~H"""
    <aside class="bp-onix-preview" data-test-id="onix-preview" data-bp-type={@type}>
      <header class="bp-onix-preview-header">
        <span class="bp-onix-preview-title"><%= gettext("ONIX 3.0 preview") %></span>
        <span :if={@error} class="bp-onix-preview-error" title={inspect(@error)}><%= gettext("export failed") %></span>
        <span :if={!@error && @xml} class="bp-onix-preview-meta">
          <%= ngettext("1 byte", "%{count} bytes", byte_size(@xml)) %>
        </span>
      </header>
      <pre :if={@xml} class="bp-onix-preview-body"><code><%= @xml %></code></pre>
      <div :if={!@xml && !@error} class="bp-onix-preview-empty">
        <%= gettext("Start editing to see ONIX") %>
      </div>
    </aside>
    """
  end
end

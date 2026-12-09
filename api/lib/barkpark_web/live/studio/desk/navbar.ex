defmodule BarkparkWeb.Studio.Desk.Navbar do
  @moduledoc """
  The shared tabs for Desk and its sibling Studio tools. The canonical
  Studio nav model supplies tab order, access, and disabled reasons.
  Structure follows an explicit Desk visit or the workspace default and
  saved Classic Studio choice. Vision and plugin-contributed Desk tools
  extend the menu without changing the tab set measured by
  `data-test-id="top-menu-tab"`.

  Below 900 px, More also lists the tabs that normally sit beside it.
  The browser handles the popover's Tab and Escape behavior. The enclosing
  Studio bar is the navigation landmark.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Content
  alias BarkparkWeb.Studio.Desk.Panes
  alias BarkparkWeb.Studio.ReturnTo
  alias BarkparkWeb.Studio.StudioLive.Paths
  alias BarkparkWeb.StudioComponents.Nav

  attr :dataset, :string, required: true
  attr :desk_base, :string, default: nil
  attr :desk_mode, :atom, default: :classic
  attr :scope_prefix, :string, default: ""
  attr :current_path, :string, default: nil
  attr :admin?, :boolean, default: false
  attr :ops?, :boolean, default: true
  attr :workspace_id, :string, default: nil

  attr :desk_uri, :string,
    default: nil,
    doc: "the page's URL, whose perspective follows Studio navigation"

  def tabs(assigns) do
    {main, more} = split(assigns)
    assigns = assign(assigns, main: main, more: more)

    ~H"""
    <div class="studio-bar-tabs dk-nav">
      <a
        :for={tab <- @main}
        href={tab.href}
        class={["studio-tab dk-nav-tab", tab.active && "active"]}
        aria-label={tab.label}
        aria-current={tab.active && "page"}
        data-test-id={tab.test_id}
      >{tab.label}</a>
      <button
        :if={@main != [] or @more != []}
        type="button"
        class="dk-nav-more"
        popovertarget="dk-nav-more"
        aria-label={gettext("More sections")}
        title={gettext("More sections")}
        style="anchor-name: --dk-nav-more"
      >
        <BarkparkWeb.Studio.Desk.Glyph.glyph name="ellipsis-horizontal" />
      </button>
      <div
        :if={@main != [] or @more != []}
        id="dk-nav-more"
        popover
        class="dk-nav-more-list"
        style="position-anchor: --dk-nav-more; inset: auto; top: anchor(bottom); right: anchor(right); margin: 4px 0 0"
      >
        <a
          :for={tab <- @main}
          href={tab.href}
          class={["studio-tab dk-nav-item dk-nav-narrow", tab.active && "active"]}
          aria-label={tab.label}
          aria-current={tab.active && "page"}
        >{tab.label}</a>
        <%= for tab <- @more do %>
          <span
            :if={tab.disabled}
            class="studio-tab studio-tab-disabled dk-nav-item"
            role="link"
            aria-disabled="true"
            title={"#{tab.label} — #{tab.reason}"}
            aria-label={"#{tab.label} — #{tab.reason}"}
            data-test-id="top-menu-tab-disabled"
          >{tab.label}</span>
          <a
            :if={!tab.disabled}
            href={tab.href}
            class={["studio-tab dk-nav-item", tab.active && "active"]}
            aria-label={tab.label}
            aria-current={tab.active && "page"}
            data-test-id={tab.test_id}
            data-desk-tool={tab.desk_tool?}
          >{tab.label}</a>
        <% end %>
      </div>
    </div>
    """
  end

  @doc "The scoped Desk route for a caller admitted to the workspace."
  def desk_base(assigns, dataset) do
    if assigns[:shares_admin?] == true or assigns[:live_scope_authorized_grade] == :member do
      ws = assigns[:current_workspace]
      project = assigns[:current_project]
      prefix = Paths.scope_prefix(ws && ws.slug, project && project.slug)

      if prefix != "", do: Paths.studio_path(prefix, ["_desk"], dataset)
    end
  end

  @doc "Carry the Desk context over a sibling page's own navigation."
  def keep_context(target, %URI{query: query}) when is_binary(query) do
    context =
      query
      |> URI.decode_query()
      |> Map.take(~w(dataset perspective structure))
      |> Map.filter(fn
        {"perspective", value} -> value == "published"
        {"structure", value} -> value == "desk"
        {"dataset", _value} -> true
      end)

    if map_size(context) == 0, do: target, else: put_query(URI.parse(target), context)
  end

  def keep_context(target, _uri), do: target

  @doc "Resolve the visible tabs and the More menu, in display order."
  @spec split(map()) :: {[map()], [map()]}
  def split(assigns) do
    [structure, media, api | _] =
      Nav.default_top_menu_entries(
        assigns.dataset,
        assigns[:scope_prefix] || "",
        assigns[:admin?] == true,
        assigns[:current_path]
      )

    desk_base = assigns[:desk_base]
    published? = Panes.perspective(assigns[:desk_uri]) == :published

    structure_href =
      if desk_base && assigns[:desk_mode] in [:default_desk, :explicit_desk],
        do: desk_base,
        else: structure.path

    in_bar = %{
      structure.path => structure_href,
      media.path => media.path,
      api.path => api.path
    }

    vision_path =
      if desk_base && (assigns[:admin?] == true or assigns[:desk_mode] != :classic),
        do: desk_base <> "/_tools/vision"

    on_vision? = vision_path != nil and assigns[:current_path] == vision_path

    tabs =
      assigns
      |> Map.put(:desk_tools?, assigns[:admin?] == true and is_binary(desk_base))
      |> Nav.top_menu_tabs()
      |> Enum.map(&view(&1, in_bar, assigns[:current_path]))

    on_tool? = on_vision? or Enum.any?(tabs, &(&1.desk_tool? and &1.active))

    {main, more} =
      tabs
      |> Enum.map(fn tab ->
        if tab.href == structure_href and on_tool?, do: %{tab | active: false}, else: tab
      end)
      |> Enum.split_with(&(&1.in_bar and not &1.disabled))

    main =
      if vision_path do
        vision = %{
          label: gettext("Vision"),
          href: vision_path,
          active: on_vision?,
          disabled: false,
          test_id: nil
        }

        index = Enum.find_index(main, &(&1.href == structure_href))
        List.insert_at(main, if(index, do: index + 1, else: 0), vision)
      else
        main
      end

    {Enum.map(main, &with_context(&1, assigns, published?)),
     Enum.map(more, &with_context(&1, assigns, published?))}
  end

  defp with_context(%{disabled: true} = tab, _assigns, _published?), do: tab

  defp with_context(tab, assigns, published?) do
    case URI.parse(tab.href) do
      %URI{scheme: nil, host: nil, path: "/" <> _} = uri ->
        local_context(tab, uri, assigns, published?)

      _ ->
        tab
    end
  end

  defp local_context(tab, uri, assigns, published?) do
    context = link_context(uri.path, assigns, published?)

    # Projects keeps the instance-wide board path. Its return link carries
    # the Studio scope, as do Chat and Style's existing return links.
    return_to =
      if uri.path == "/admin/projects",
        do: assigns[:current_path],
        else: URI.decode_query(uri.query || "")["return_to"]

    context =
      case ReturnTo.sanitize(return_to) do
        nil ->
          context

        path ->
          source = URI.parse(path)
          return_url = put_query(source, link_context(source.path, assigns, published?))
          Map.put(context, "return_to", return_url)
      end

    if map_size(context) == 0, do: tab, else: %{tab | href: put_query(uri, context)}
  end

  defp link_context(path, assigns, published?) do
    prefix = assigns[:scope_prefix] || ""
    dataset = assigns.dataset
    desk_base = assigns[:desk_base]

    desk_link? =
      is_binary(desk_base) and
        (path == desk_base or String.starts_with?(path, desk_base <> "/"))

    project_page? =
      path in [
        prefix <> "/studio/settings",
        prefix <> "/studio/chat",
        prefix <> "/studio/connectors"
      ]

    # Keep the return target across scoped sibling pages after an explicit
    # Desk visit, even when the browser has a saved Classic choice.
    explicit_desk? =
      assigns[:desk_mode] == :explicit_desk and is_binary(desk_base) and
        not desk_link? and String.starts_with?(path, prefix <> "/")

    for {key, value, keep?} <- [
          {"dataset", dataset, project_page? and dataset != Content.default_dataset()},
          {"perspective", "published", published?},
          {"structure", "desk", explicit_desk?}
        ],
        keep?,
        into: %{},
        do: {key, value}
  end

  defp put_query(uri, context) when map_size(context) == 0, do: URI.to_string(uri)

  defp put_query(uri, context) do
    query = URI.decode_query(uri.query || "") |> Map.merge(context)
    URI.to_string(%{uri | query: URI.encode_query(query)})
  end

  defp view(tab, in_bar, current_path) do
    disabled = tab[:disabled] == true
    tool? = tab[:desk_tool?] == true

    %{
      label: Nav.tab_label(tab.label),
      href: Map.get(in_bar, tab[:path], tab[:path]),
      in_bar: Map.has_key?(in_bar, tab[:path]),
      active: not disabled and Nav.plugin_tab_active?(tab, current_path),
      disabled: disabled,
      reason: if(disabled, do: Nav.disabled_reason(tab)),
      test_id: unless(tool?, do: "top-menu-tab"),
      desk_tool?: tool?
    }
  end
end

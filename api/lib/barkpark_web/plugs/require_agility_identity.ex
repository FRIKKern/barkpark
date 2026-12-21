defmodule BarkparkWeb.Plugs.RequireAgilityIdentity do
  @moduledoc """
  Report missing credentials on a dated Agility draft save before the workspace
  membership check. This only refuses anonymous requests. All signed-in callers
  still pass through the usual membership, CSRF and write checks.
  """

  alias Barkpark.Content.AgilityPage
  alias BarkparkWeb.Plugs.RequireToken

  def init(opts), do: opts

  def call(
        %{
          path_params: %{"api_version" => _},
          body_params: %{"mutations" => mutations}
        } = conn,
        _opts
      )
      when is_list(mutations) do
    if is_nil(conn.assigns[:api_token]) and is_nil(conn.assigns[:current_user]) and
         Enum.any?(mutations, &page_save?/1) do
      RequireToken.deny(conn, {:error, :unauthorized})
    else
      conn
    end
  end

  def call(conn, _opts), do: conn

  defp page_save?(%{"patch" => %{"id" => "drafts." <> _, "set" => changes} = patch}),
    do: patch["type"] in [nil, "page"] and AgilityPage.page?(changes)

  defp page_save?(_), do: false
end

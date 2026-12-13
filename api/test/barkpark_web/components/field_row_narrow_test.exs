defmodule BarkparkWeb.Components.FieldRowNarrowTest do
  @moduledoc """
  At 390px the typed Bokbasen form in Studio Settings clipped its inputs and
  hint URLs: 399px of content in a 340px card. `bp_field_row` was a grid with a
  12rem label column, so at phone width the control column was left about
  40px. The row is now a wrapping flex line (the control drops under the
  label when both do not fit), and a hint breaks a long URL.

  These tests read the rendered markup; the layout itself is checked in a
  browser. Each predicate has a control on the old markup so a revert reds.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.Component, only: [sigil_H: 2]
  import Phoenix.LiveViewTest
  import BarkparkWeb.StudioComponents.Controls

  @old_row ~S|<div style="display: grid; grid-template-columns: minmax(0, 12rem) minmax(0, 1fr); gap: 16px; align-items: start; margin-bottom: 16px;"><label class="form-label" style="margin: 8px 0 0;">X</label><div style="min-width: 0;"><p class="text-sm" style="margin: 6px 0 0; color: var(--muted-text);">h</p></div></div>|

  defp row_html do
    assigns = %{}

    rendered_to_string(~H"""
    <.bp_field_row label="Bokbasen API base URL" for="api_base">
      <input id="api_base" class="form-input" />
      <:hint>Sandbox: https://api-sandbox.bokbasen.io</:hint>
    </.bp_field_row>
    """)
  end

  defp style_of(html, selector) do
    html
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(selector)
    |> LazyHTML.attribute("style")
    |> List.first()
    |> Kernel.||("")
  end

  # The row wraps instead of reserving a fixed label column.
  defp row_wraps?(html) do
    style = style_of(html, "div:first-child")

    style =~ "display: flex" and style =~ "flex-wrap: wrap" and
      not (style =~ "grid-template-columns")
  end

  # The control has a floor wide enough to force the wrap, and can shrink.
  defp control_flexes?(html) do
    style = style_of(html, "div:first-child > div")
    style =~ "flex: 1 1 14rem" and style =~ "min-width: 0"
  end

  defp label_fixed?(html), do: style_of(html, "label") =~ "flex: 0 0 12rem"

  defp hint_breaks?(html), do: style_of(html, "p") =~ "overflow-wrap: anywhere"

  test "bp_field_row wraps the control under the label when both do not fit" do
    html = row_html()
    assert row_wraps?(html)
    assert control_flexes?(html)
    assert label_fixed?(html)
    assert hint_breaks?(html)
  end

  test "the predicates red on the old grid row" do
    refute row_wraps?(@old_row)
    refute control_flexes?(@old_row)
    refute label_fixed?(@old_row)
    refute hint_breaks?(@old_row)
  end

  describe "Studio Settings typed Bokbasen form" do
    @admin_token "field-row-narrow-admin"
    @settings_path "/w/default/p/default/studio/settings"

    setup %{conn: conn} do
      Barkpark.TenancyFixtures.ensure_default_scope!()

      {:ok, _} =
        Barkpark.Auth.create_token(
          @admin_token,
          "field-row admin",
          "production",
          ["read", "write", "admin"],
          Barkpark.TenancyFixtures.default_workspace_id!()
        )

      {:ok, conn: init_test_session(conn, %{"api_token" => @admin_token})}
    end

    # Plugins-off: needs onixedit's bokbasen settings_schema for the typed form.
    @tag :requires_plugins
    test "every piece that set the 399px width can now shrink or wrap", %{conn: conn} do
      {:ok, view, _html} = live(conn, @settings_path)

      html =
        view
        |> form("form[phx-submit=load]", %{plugin_name: "bokbasen"})
        |> render_submit()

      doc = LazyHTML.from_document(html)
      typed = LazyHTML.query(doc, ~s(form[data-preset="bokbasen"]))

      # The fieldset's default min-width is min-content; it must be able to shrink.
      [fieldset] = typed |> LazyHTML.query("fieldset") |> LazyHTML.attribute("style")
      assert fieldset =~ "min-width: 0"

      # Every field row in the typed form is the wrapping row.
      rows = LazyHTML.query(typed, "[data-field-row]")
      assert Enum.count(rows) == 5

      for style <- LazyHTML.attribute(rows, "style") do
        assert style =~ "flex-wrap: wrap"
      end

      # Text, URL and secret inputs shrink beside their Reveal button.
      for name <- ~w(api_base oauth_token_url client_id client_secret) do
        [style] =
          typed |> LazyHTML.query(~s(input[name="#{name}"])) |> LazyHTML.attribute("style")

        assert style =~ "min-width: 0", "#{name} cannot shrink"
      end

      # The Save / Delete row wraps when a confirm opens beside it.
      assert typed
             |> LazyHTML.query("form > div")
             |> LazyHTML.attribute("style")
             |> Enum.any?(&(&1 =~ "flex-wrap: wrap"))
    end
  end
end

defmodule BarkparkWeb.Studio.DeskEditorFieldsTest do
  @moduledoc """
  Field journeys J13, J14, J30, J31 and B04 through the Desk pane and the
  plain Studio form. Edits assert the stored draft as well as the control.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content}
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.{DeskLive, StudioLive}

  @dataset "production"
  @form "#editor-form"

  setup %{conn: conn} do
    {ws, project} = Barkpark.TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]
    n = System.unique_integer([:positive])
    type = "w1_kinds_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "W1 kinds #{n}",
          "visibility" => "public",
          "groups" => [
            %{"name" => "main", "title" => "Main"},
            %{"name" => "more", "title" => "More"}
          ],
          "fields" => [
            %{
              "name" => "title",
              "title" => "Title",
              "type" => "string",
              "group" => "main",
              "validation" => [
                %{"required" => true},
                %{"max" => 40, "level" => "warning", "message" => "Over 40 chars warns."}
              ]
            },
            %{"name" => "slug", "title" => "Slug", "type" => "slug", "group" => "main"},
            %{
              "name" => "email",
              "title" => "Email",
              "type" => "email",
              "group" => "main",
              "validation" => [
                %{"pattern" => "^[^@\\s]+@[^@\\s]+$", "message" => "Not an email."}
              ]
            },
            %{
              "name" => "count",
              "title" => "Count",
              "type" => "number",
              "group" => "main",
              "validation" => [%{"min" => 1}, %{"max" => 10}]
            },
            %{
              "name" => "price",
              "title" => "Price",
              "type" => "number",
              "group" => "main"
            },
            %{"name" => "isEvent", "title" => "Is event", "type" => "boolean", "group" => "main"},
            %{
              "name" => "eventDay",
              "title" => "Event day",
              "type" => "date",
              "group" => "main",
              "visibleWhen" => %{"field" => "isEvent", "operator" => "eq", "value" => true}
            },
            %{
              "name" => "startsAt",
              "title" => "Starts at",
              "type" => "datetime",
              "group" => "main"
            },
            %{
              "name" => "category",
              "title" => "Category",
              "type" => "select",
              "group" => "main",
              "options" => [
                %{"value" => "news", "title" => "News"},
                %{"value" => "feature", "title" => "Feature"}
              ]
            },
            %{
              "name" => "tone",
              "title" => "Tone",
              "type" => "select",
              "group" => "main",
              "layout" => "radio",
              "options" => [
                %{"value" => "calm", "title" => "Calm"},
                %{"value" => "loud", "title" => "Loud"}
              ]
            },
            %{"name" => "tint", "title" => "Tint", "type" => "color", "group" => "more"},
            %{"name" => "where", "title" => "Where", "type" => "geopoint", "group" => "more"},
            %{"name" => "raw", "title" => "Raw JSON", "type" => "object", "group" => "more"},
            %{"name" => "code", "title" => "Code", "type" => "source", "group" => "more"},
            %{
              "name" => "labels",
              "title" => "Labels",
              "type" => "arrayOf",
              "group" => "more",
              "of" => %{
                "type" => "select",
                "options" => [
                  %{"value" => "a", "title" => "Label A"},
                  %{"value" => "b", "title" => "Label B"}
                ]
              }
            },
            %{
              "name" => "seo",
              "title" => "SEO",
              "type" => "composite",
              "group" => "more",
              "fields" => [%{"name" => "metaTitle", "title" => "Meta title", "type" => "string"}]
            }
          ]
        },
        @dataset,
        scope
      )

    id = "w1k-#{n}"

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => id,
          "title" => "Kinds one",
          "content" => %{
            "email" => "a@b.no",
            "count" => 3,
            "price" => 9.5,
            "isEvent" => false,
            "startsAt" => "2026-11-10T09:30:00Z",
            "category" => "news",
            "tone" => "calm",
            "tint" => "#ff8800",
            "where" => %{"_type" => "geopoint", "lat" => 59.9, "lng" => 10.7},
            "raw" => %{"a" => 1, "b" => [1, 2]},
            "code" => "line one\nline two",
            "labels" => ["a"],
            "seo" => %{"metaTitle" => "Meta"}
          }
        },
        @dataset,
        scope
      )

    raw = "field-journeys-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "field journeys", @dataset, ~w(read write admin), ws.id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    root = "/w/#{ws.slug}/p/#{project.slug}/d/#{@dataset}/studio"

    {:ok, conn: conn, root: root, type: type, id: id, scope: scope}
  end

  defp open(c) do
    {path, module, form} =
      case c.surface do
        :desk -> {"/_desk/#{c.type};#{c.id}", DeskLive, "[data-pane-editing] #{@form}"}
        :studio -> {"/#{c.type}/#{c.id}", StudioLive, @form}
      end

    {:ok, view, _html} = live(c.conn, c.root <> path)
    render_async(view, 5_000)
    assert view.module == module
    assert has_element?(view, form), "#{c.surface} did not render its editor form"
    view
  end

  defp select_group(view, group) do
    view |> element(~s([role="tab"][phx-value-group="#{group}"])) |> render_click()
  end

  defp change(view, name, value) do
    view
    |> form(@form)
    |> render_change(%{"doc" => %{name => value}, "_target" => ["doc", name]})
  end

  defp stored(c), do: Content.fetch_doc_with_draft(c.type, c.id, @dataset, c.scope)

  defp publish(view, :studio) do
    EditorPost.press_on(view, element(view, ~s(button[phx-click="publish"])))
  end

  defp publish(view, :desk) do
    EditorPost.press_on(view, element(view, "[data-pane-editing] button[data-desk-publish]"))
  end

  test "both surfaces register all seven field journeys without skip tags" do
    required =
      ~w(field_errors field_warning groups_and_composite checkbox_list conditional_boolean select_radio_dates scalar_and_read_only)a

    tests = __MODULE__.__ex_unit__().tests
    filters = ExUnit.configuration()
    include = Keyword.get(filters, :include, [])
    exclude = Keyword.get(filters, :exclude, [])

    for surface <- [:desk, :studio] do
      journeys = Enum.filter(tests, &(&1.tags[:surface] == surface))
      assert length(journeys) >= 7, "#{surface} must exercise at least seven field journeys"

      covered = MapSet.new(journeys, & &1.tags[:journey])
      missing = MapSet.difference(MapSet.new(required), covered)

      assert MapSet.size(missing) == 0,
             "#{surface} is missing #{inspect(MapSet.to_list(missing))}"

      for journey <- journeys do
        assert ExUnit.Filters.eval(include, exclude, journey.tags, tests) == :ok,
               "#{journey.name} is filtered out"

        refute Map.has_key?(journey.tags, :skip), "#{journey.name} is tagged skip"

        refute Map.has_key?(journey.tags, :desk_editor_red),
               "#{journey.name} is tagged desk_editor_red"
      end
    end
  end

  for surface <- [:desk, :studio] do
    describe "#{surface} field journeys" do
      @describetag surface: surface

      @tag journey: :field_errors
      test "J13 field errors appear on their inputs and prevent publishing", c do
        view = open(c)
        select_group(view, "main")

        email_error = ~s|#{@form} .editor-field.has-error:has([name="doc[email]"]) .field-errors|
        count_error = ~s|#{@form} .editor-field.has-error:has([name="doc[count]"]) .field-errors|
        refute has_element?(view, email_error)
        refute has_element?(view, count_error)

        change(view, "email", "not-an-email")
        change(view, "count", "42")

        assert has_element?(view, email_error, "Not an email."),
               "Email must display its own format error"

        assert has_element?(view, count_error, "Must be at most 10"),
               "Count must display its own maximum error"

        {doc, _, _} = stored(c)
        assert doc.content["email"] == "not-an-email"
        assert doc.content["count"] == 42

        case c.surface do
          :desk ->
            assert has_element?(view, "[data-pane-editing] button[data-desk-publish][disabled]")

          :studio ->
            publish(view, :studio)
            assert render(view) =~ "Fix validation errors before publishing"
        end

        {_doc, _draft?, published?} = stored(c)
        refute published?
      end

      @tag journey: :field_warning
      test "J13 a warning is displayed and the warned draft can be published", c do
        view = open(c)
        select_group(view, "main")
        title = "A title that is clearly over forty characters"
        change(view, "title", title)

        warning = ~s|#{@form} .editor-field.has-warning:has([name="doc[title]"]) .field-warnings|
        assert has_element?(view, warning, "Over 40 chars warns.")
        assert has_element?(view, ~s(#{@form} [data-test-id="validation-warnings"]))

        publish(view, c.surface)
        {doc, draft?, published?} = stored(c)
        assert published?
        refute draft?
        assert doc.title == title
      end

      @tag journey: :groups_and_composite
      test "J14 groups switch the fields and a composite keeps its saved input", c do
        view = open(c)
        select_group(view, "main")
        assert has_element?(view, ~s(#{@form} input[name="doc[email]"]))
        refute has_element?(view, ~s(#{@form} [name="doc[tint]"]))

        select_group(view, "more")

        assert has_element?(view, ~s([role="tab"][aria-selected="true"]), "More")
        assert has_element?(view, ~s(#{@form} input[name="doc[tint]"]))
        refute has_element?(view, ~s(#{@form} [name="doc[email]"]))

        meta = "doc[seo].metaTitle"
        assert has_element?(view, ~s(#{@form} input[name="#{meta}"][value="Meta"]))
        view |> form(@form, %{meta => "Revised meta"}) |> render_change(%{"_target" => [meta]})
        {doc, _, _} = stored(c)
        assert doc.content["seo"]["metaTitle"] == "Revised meta"
      end

      @tag journey: :checkbox_list
      test "J14 a list of options renders checkboxes and stores checked values", c do
        view = open(c)
        select_group(view, "more")
        boxes = ~s(#{@form} input[type="checkbox"][name="doc[labels][]"])

        assert has_element?(view, boxes <> ~s([value="a"][checked]))
        assert has_element?(view, boxes <> ~s|[value="b"]:not([checked])|)

        change(view, "labels", ["", "a", "b"])
        {doc, _, _} = stored(c)
        assert doc.content["labels"] == ["a", "b"]
      end

      @tag journey: :conditional_boolean
      test "J30 the boolean switch reveals and hides the conditional date", c do
        view = open(c)
        select_group(view, "main")
        switch = ~s(#{@form} input[type="checkbox"][name="doc[isEvent]"])
        date = ~s(#{@form} input[type="date"][name="doc[eventDay]"])

        assert has_element?(view, switch <> ":not([checked])")
        refute has_element?(view, date)

        change(view, "isEvent", "true")

        assert has_element?(view, date), "Turning on Is event must reveal Event day"
        {doc, _, _} = stored(c)
        assert doc.content["isEvent"] === true

        change(view, "isEvent", "false")

        refute has_element?(view, date)
        {doc, _, _} = stored(c)
        assert doc.content["isEvent"] === false
      end

      @tag journey: :select_radio_dates
      test "J31 select, radio, date and datetime each render and save their value", c do
        view = open(c)
        select_group(view, "main")

        assert has_element?(
                 view,
                 ~s(#{@form} select[name="doc[category]"] option[value="news"][selected])
               )

        assert has_element?(
                 view,
                 ~s(#{@form} input[type="radio"][name="doc[tone]"][value="calm"][checked])
               )

        assert has_element?(
                 view,
                 ~s(#{@form} input[type="hidden"][name="doc[startsAt]"][data-datetime-value])
               )

        datetime =
          case c.surface do
            :desk -> ~s(input[type="text"][data-datetime-text][aria-label="Starts at"])
            :studio -> ~s(input[type="datetime-local"][aria-label="Starts at"])
          end

        assert has_element?(view, "#{@form} #{datetime}")
        change(view, "isEvent", "true")
        assert has_element?(view, ~s(#{@form} input[type="date"][name="doc[eventDay]"]))

        edits = %{
          "category" => "feature",
          "tone" => "loud",
          "eventDay" => "2026-12-24",
          "startsAt" => "2026-12-01T07:15:00Z"
        }

        for {name, value} <- edits, do: change(view, name, value)
        {doc, _, _} = stored(c)
        assert Map.take(doc.content, Map.keys(edits)) == edits
      end

      @tag journey: :scalar_and_read_only
      test "B04 number, slug, color, read-only JSON and source render their actual values", c do
        view = open(c)
        select_group(view, "main")

        assert has_element?(
                 view,
                 ~s(#{@form} input[name="doc[count]"][inputmode="numeric"][value="3"])
               )

        assert has_element?(
                 view,
                 ~s(#{@form} input[name="doc[price]"][inputmode="numeric"][value="9.5"])
               )

        generate = ~s(#{@form} button[phx-click="slug-generate"][phx-value-field="slug"])
        assert has_element?(view, generate, "Generate")
        EditorPost.press_on(view, element(view, generate))
        assert has_element?(view, ~s(#{@form} input[name="doc[slug]"][value="kinds-one"]))

        select_group(view, "more")

        assert has_element?(
                 view,
                 ~s(#{@form} input[type="hidden"][name="doc[tint]"][value="#ff8800"])
               )

        assert has_element?(view, ~s(#{@form} input[type="color"]))
        assert has_element?(view, ~s(#{@form} [data-readonly-field="raw"] pre), ~s("a": 1))
        assert has_element?(view, ~s(#{@form} [data-readonly-field="where"] pre), ~s("lat": 59.9))
        assert has_element?(view, ~s(#{@form} [data-source-field] pre), "line two")

        refute has_element?(
                 view,
                 ~s(#{@form} [name="doc[raw]"], #{@form} [name="doc[where]"], #{@form} [name="doc[code]"])
               )

        refute render(view) =~ "[object Object]"

        change(view, "tint", "#123456")
        {doc, _, _} = stored(c)
        assert doc.content["tint"] == "#123456"
        assert doc.content["slug"] == %{"_type" => "slug", "current" => "kinds-one"}
        assert doc.content["raw"] == %{"a" => 1, "b" => [1, 2]}
        assert doc.content["where"] == %{"_type" => "geopoint", "lat" => 59.9, "lng" => 10.7}
        assert doc.content["code"] == "line one\nline two"
      end
    end
  end
end

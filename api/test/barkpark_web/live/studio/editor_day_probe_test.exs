defmodule BarkparkWeb.Studio.EditorDayProbeTest do
  use BarkparkWeb.ConnCase, async: false
  import BarkparkWeb.EditorDay

  # name => {old value, new field}
  defp changes do
    sel = %{"type" => "select", "options" => ["red", "blue"]}
    obj = %{"type" => "composite", "fields" => [%{"name" => "a", "type" => "string"}, %{"name" => "on", "type" => "boolean"}, Map.put(sel, "name", "pick")]}
    loc = %{"type" => "localizedText", "languages" => ["nob", "eng"], "format" => "plain"}

    %{
      "text_to_rich" => {"First line\nSecond line\n\nPrice < 100 & > 50 <ok>", %{"type" => "richText"}},
      "string_to_object" => {"old words", obj},
      "list_to_object" => {[%{"_key" => "a", "a" => "x"}], obj},
      "object_to_list" => {%{"a" => "x", "z" => 1}, %{"type" => "arrayOf", "of" => obj}},
      "string_to_list" => {"old words", %{"type" => "arrayOf", "of" => %{"type" => "string"}}},
      "string_to_ticks" => {"old words", %{"type" => "arrayOf", "of" => sel}},
      "string_to_bool" => {"yes, on Mondays", %{"type" => "boolean"}},
      "number_to_bool" => {7, %{"type" => "boolean"}},
      "string_to_number" => {"about 5", %{"type" => "number"}},
      "string_to_date" => {"next week", %{"type" => "date"}},
      "string_to_datetime" => {"next week", %{"type" => "datetime"}},
      "string_to_color" => {"dark red", %{"type" => "color"}},
      "string_to_select" => {"green", sel},
      "string_to_radio" => {"green", Map.put(sel, "layout", "radio")},
      "string_to_ref" => {"old words", %{"type" => "reference", "refType" => "page"}},
      "string_to_image" => {"old words", %{"type" => "image"}},
      "string_to_slug" => {"old words", %{"type" => "slug"}},
      "string_to_localized" => {"old words", loc},
      "localized_lang_gone" => {%{"nob" => "a", "deu" => "b"}, loc},
      "rich_to_text" => {[%{"_type" => "block", "_key" => "k", "style" => "normal", "markDefs" => [], "children" => [%{"_type" => "span", "_key" => "s", "text" => "hi", "marks" => []}]}], %{"type" => "text"}},
      "object_to_string" => {%{"a" => "x"}, %{"type" => "string"}},
      "list_to_string" => {["x", "y"], %{"type" => "string"}},
      "object_to_ref" => {%{"a" => "x"}, %{"type" => "reference", "refType" => "page"}},
      "object_to_image" => {%{"a" => "x"}, %{"type" => "image"}},
      "list_to_image" => {[%{"url" => "/a.png"}], %{"type" => "image"}},
      "object_to_rich" => {%{"nob" => "x"}, %{"type" => "richText"}},
      "objects_to_strings" => {[%{"a" => "x"}, "y"], %{"type" => "arrayOf", "of" => %{"type" => "string"}}},
      "strings_to_objects" => {["x", "y"], %{"type" => "arrayOf", "of" => obj}},
      "strings_to_refs" => {["x y", "z"], %{"type" => "arrayOf", "of" => %{"type" => "reference", "refType" => "page"}}},
      "strings_to_images" => {["/x.png", "z"], %{"type" => "arrayOf", "of" => %{"type" => "image"}}},
      "renamed_sub" => {%{"a" => "x", "old" => "words", "pick" => "green"}, obj},
      "sub_struct" => {%{"a" => %{"x" => 1}, "on" => "maybe", "pick" => "green"}, obj},
      "rows" => {[%{"_key" => "1", "a" => "x", "old" => "w", "pick" => "green"}, %{"_key" => "2", "a" => "y", "on" => "maybe"}], %{"type" => "arrayOf", "of" => obj}},
      "rows_keyless" => {[%{"a" => "x", "old" => "w", "pick" => "green"}, %{"a" => "y"}], %{"type" => "arrayOf", "of" => obj}}
    }
  end

  for view <- [:desk, :classic] do
    test "#{view}: each changed field alone" do
      for {name, {old, field}} <- Enum.sort(changes()) do
        fields = [%{"name" => "title", "type" => "string"}, %{"name" => "probe", "type" => "string"}, Map.put(field, "name", name)]
        content = %{"probe" => "p", name => old}
        c = day(fields, content)
        try do
          c = open(c, unquote(view))
          was = stored(c)
          now = edit(c, "doc[probe]", "pX")
          case diff(Map.delete(was, "probe"), Map.delete(now, "probe")) do
            [] -> IO.puts("OBS #{unquote(view)} #{name}: held#{if now["probe"] != "pX", do: " BUT NOT SAVED"}")
            d -> IO.puts("OBS #{unquote(view)} #{name}: CHANGED #{Enum.join(d, " | ")}")
          end
        rescue
          e -> IO.puts("OBS #{unquote(view)} #{name}: CRASH #{e |> Exception.message() |> String.slice(0, 300) |> String.replace("\n", " ")}")
        catch
          k, e -> IO.puts("OBS #{unquote(view)} #{name}: EXIT #{inspect({k, e}) |> String.slice(0, 300)}")
        end
      end
    end
  end
end

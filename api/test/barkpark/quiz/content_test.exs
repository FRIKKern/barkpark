defmodule Barkpark.Quiz.ContentTest do
  @moduledoc "P3 hq-p3-schema: quiz content type, doc→question parser, loader + fallback."
  use Barkpark.DataCase, async: true

  alias Barkpark.Content.SchemaDefinition
  alias Barkpark.Quiz
  alias Barkpark.Quiz.Content

  describe "to_question/2" do
    test "parses a full quiz content map (answer = the correct choice id)" do
      content = %{
        "prompt" => "Capital of Norway?",
        "time_limit" => 30,
        "choices" => [
          %{"id" => "a", "label" => "Oslo", "correct" => true},
          %{"id" => "b", "label" => "Bergen"}
        ]
      }

      q = Content.to_question(content, "quiz-1")
      assert q.id == "quiz-1"
      assert q.prompt == "Capital of Norway?"
      assert q.time_limit == 30
      assert q.choices == [%{id: "a", label: "Oslo"}, %{id: "b", label: "Bergen"}]
      assert q.answer == "a"
    end

    test "degrades gracefully on missing fields" do
      q = Content.to_question(%{}, "q")
      assert q.prompt == ""
      assert q.choices == []
      assert q.answer == nil
      assert q.time_limit == 20
    end

    test "a choice with no id is named by its _key, and so is the answer" do
      content = %{
        "choices" => [
          %{"_key" => "k1", "label" => "Oslo", "correct" => true},
          %{"_key" => "k2", "label" => "Bergen"},
          %{"_key" => "k3", "id" => "c", "label" => "Tromsø"}
        ]
      }

      q = Content.to_question(content, "q")

      assert q.choices == [
               %{id: "k1", label: "Oslo"},
               %{id: "k2", label: "Bergen"},
               %{id: "c", label: "Tromsø"}
             ]

      assert q.answer == "k1"
    end

    test "a choice that is not a map is skipped, and choices that is not a list gives none" do
      content = %{"choices" => ["Oslo", %{"id" => "b", "label" => "Bergen", "correct" => true}]}
      q = Content.to_question(content, "q")
      assert q.choices == [%{id: "b", label: "Bergen"}]
      assert q.answer == "b"

      q = Content.to_question(%{"choices" => %{"id" => "a", "label" => "Oslo"}}, "q")
      assert q.choices == []
      assert q.answer == nil
    end

    # task-a1bc0e141b645b3f: an API publish can store any JSON here; the room
    # multiplies it by 1000 and arms a timer with it.
    test "time_limit is always a positive number" do
      tl = fn v -> Content.to_question(%{"time_limit" => v}, "q").time_limit end

      assert tl.(45) == 45
      assert tl.(2.5) == 2.5
      assert tl.("30") == 30
      assert tl.(" 7.5 ") == 7.5
      assert tl.("ten") == 20
      assert tl.("30abc") == 20
      assert tl.("") == 20
      assert tl.(0) == 20
      assert tl.(-5) == 20
      assert tl.("-5") == 20
      assert tl.(nil) == 20
      assert tl.(%{"seconds" => 30}) == 20
      assert tl.(3600) == 3600
      assert tl.(10_000_000) == 20
      assert tl.("10000000") == 20
      assert tl.(3600.5) == 20
    end

    test "only a choice whose correct is boolean true is the answer" do
      content = %{
        "choices" => [
          %{"id" => "a", "label" => "Oslo", "correct" => "false"},
          %{"id" => "b", "label" => "Bergen", "correct" => true}
        ]
      }

      assert Content.to_question(content, "q").answer == "b"

      content = %{"choices" => [%{"id" => "a", "label" => "Oslo", "correct" => "true"}]}
      assert Content.to_question(content, "q").answer == nil
    end

    test "uses title when prompt is absent" do
      assert Content.to_question(%{"title" => "T"}, "q").prompt == "T"
    end

    test "carries an optional image (nil when absent)" do
      assert Content.to_question(%{"image" => "/media/x.png"}, "q").image == "/media/x.png"
      assert Content.to_question(%{}, "q").image == nil
    end
  end

  describe "schema/0" do
    test "defines a PRIVATE quiz type with prompt + choices fields" do
      s = Content.schema()
      assert s.name == "quiz"
      # Private: the doc holds the answer key inline, so it must not be readable
      # via the anonymous public content API.
      assert s.visibility == "private"
      names = Enum.map(s.fields, & &1["name"])
      assert "prompt" in names
      assert "choices" in names
    end
  end

  describe "authoring (P4)" do
    test "the plugin registers the quiz type so quizzes can be created" do
      # Schema registration flows through the plugin's register_schemas/1
      # (Plugins.Bootstrap at boot) — the dead Content.register_schema/1
      # call-path was removed.
      [%SchemaDefinition{name: "quiz"} = s] = Barkpark.Plugins.Quiz.register_schemas([])

      assert {:ok, _} =
               Barkpark.Content.upsert_schema(
                 %{
                   "name" => s.name,
                   "title" => s.title,
                   "visibility" => s.visibility,
                   "fields" => s.fields
                 },
                 "production"
               )

      attrs =
        Map.put(Content.example_quiz(), "doc_id", "ex-#{System.unique_integer([:positive])}")

      assert {:ok, _} = Barkpark.Content.create_document("quiz", attrs, "production")
    end
  end

  describe "loader + fallback" do
    test "a missing quiz returns not_found" do
      assert {:error, :not_found} = Content.load_question("does-not-exist", "production")
    end

    test "question_or_default falls back to the Room default when not found" do
      assert Quiz.question_or_default("does-not-exist") == Barkpark.Quiz.Room.default_question()
    end
  end
end

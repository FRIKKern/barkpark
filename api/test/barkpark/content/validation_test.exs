defmodule Barkpark.Content.ValidationTest do
  @moduledoc """
  W2.2 — Phase 0 recursive validator + flat_mode parity.

  Two surfaces under test:

    * **flat_mode** — every legacy (v1) seed schema MUST round-trip unchanged
      through `Validation.validate/3`. This is the load+edit+save parity
      invariant locked by masterplan-20260425-085425 §Phase 0.
    * **v2 recursion** — composite, arrayOf, codelist, localizedText fields
      walk recursively with JSON-Pointer-ish error paths folded into
      messages. The cross-field rule evaluator is Phase 3 — the top-level
      `validations: [...]` slot is INERT in this phase (see
      `validates_validations_slot_is_inert_in_phase_0`).
  """

  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Barkpark.Content.SchemaDefinition
  alias Barkpark.Content.Validation

  # ─── flat_mode parity (legacy v1 seed schemas) ────────────────────────────

  describe "flat_mode parity — every seed schema round-trips" do
    # Mirrors api/priv/repo/seeds.exs verbatim. If a seed schema is added
    # there, mirror it here so the parity invariant stays current.
    @seed_schemas [
      %{
        "name" => "post",
        "fields" => [
          %{"name" => "title", "title" => "Title", "type" => "string"},
          %{"name" => "slug", "title" => "Slug", "type" => "slug"},
          %{
            "name" => "status",
            "title" => "Status",
            "type" => "select",
            "options" => ["draft", "published", "archived"]
          },
          %{"name" => "publishedAt", "title" => "Published At", "type" => "datetime"},
          %{"name" => "excerpt", "title" => "Excerpt", "type" => "text", "rows" => 3},
          %{"name" => "body", "title" => "Body", "type" => "richText"},
          %{"name" => "featuredImage", "title" => "Featured Image", "type" => "image"},
          %{
            "name" => "author",
            "title" => "Author",
            "type" => "reference",
            "refType" => "author"
          },
          %{"name" => "featured", "title" => "Featured Post", "type" => "boolean"}
        ]
      },
      %{
        "name" => "page",
        "fields" => [
          %{"name" => "title", "type" => "string"},
          %{"name" => "slug", "type" => "slug"},
          %{"name" => "body", "type" => "richText"},
          %{"name" => "seoTitle", "type" => "string"},
          %{"name" => "seoDescription", "type" => "text"},
          %{"name" => "heroImage", "type" => "image"}
        ]
      },
      %{
        "name" => "author",
        "fields" => [
          %{"name" => "name", "type" => "string"},
          %{"name" => "slug", "type" => "slug"},
          %{"name" => "bio", "type" => "text"},
          %{"name" => "avatar", "type" => "image"},
          %{"name" => "email", "type" => "string"},
          %{
            "name" => "role",
            "type" => "select",
            "options" => ["editor", "writer", "contributor", "admin"]
          }
        ]
      },
      %{
        "name" => "category",
        "fields" => [
          %{"name" => "title", "type" => "string"},
          %{"name" => "slug", "type" => "slug"},
          %{"name" => "description", "type" => "text"},
          %{"name" => "color", "type" => "color"}
        ]
      },
      %{
        "name" => "project",
        "fields" => [
          %{"name" => "title", "type" => "string"},
          %{"name" => "slug", "type" => "slug"},
          %{"name" => "client", "type" => "string"},
          %{
            "name" => "status",
            "type" => "select",
            "options" => ["planning", "active", "completed", "archived"]
          },
          %{"name" => "description", "type" => "richText"},
          %{"name" => "coverImage", "type" => "image"},
          %{"name" => "startDate", "type" => "datetime"},
          %{"name" => "featured", "type" => "boolean"}
        ]
      },
      %{
        "name" => "siteSettings",
        "fields" => [
          %{"name" => "title", "type" => "string"},
          %{"name" => "description", "type" => "text"},
          %{"name" => "logo", "type" => "image"},
          %{"name" => "analyticsId", "type" => "string"}
        ]
      },
      %{
        "name" => "navigation",
        "fields" => [
          %{"name" => "title", "type" => "string"}
        ]
      },
      %{
        "name" => "colors",
        "fields" => [
          %{"name" => "primary", "type" => "color"},
          %{"name" => "secondary", "type" => "color"},
          %{"name" => "accent", "type" => "color"}
        ]
      }
    ]

    @sample_content_by_schema %{
      "post" => %{
        title: "Hello World",
        content: %{
          "slug" => "hello-world",
          "status" => "published",
          "publishedAt" => "2026-04-12T09:11:20Z",
          "excerpt" => "An excerpt",
          "body" => "Body text",
          "featured" => true
        }
      },
      "page" => %{title: "Home", content: %{"slug" => "home", "body" => "Welcome"}},
      "author" => %{
        title: "Knut",
        content: %{"name" => "Knut", "email" => "k@example.com", "role" => "admin"}
      },
      "category" => %{
        title: "Technology",
        content: %{"slug" => "technology", "color" => "#3b82f6"}
      },
      "project" => %{
        title: "Website Redesign",
        content: %{"slug" => "redesign", "client" => "Acme", "status" => "active"}
      },
      "siteSettings" => %{
        title: "Studio",
        content: %{"description" => "Site", "analyticsId" => "G-X"}
      },
      "navigation" => %{title: "Main", content: %{}},
      "colors" => %{
        title: "Brand Colors",
        content: %{"primary" => "#3b82f6", "secondary" => "#6366f1", "accent" => "#f59e0b"}
      }
    }

    test "every seed schema validates a sample document" do
      for schema <- @seed_schemas do
        name = schema["name"]
        %{title: title, content: content} = Map.fetch!(@sample_content_by_schema, name)

        validated = Validation.validate(content, title, schema)

        assert match?({:ok, ^content}, validated),
               "flat_mode parity broken for seed schema '#{name}' — see masterplan §Phase 0; got: #{inspect(validated)}"
      end
    end

    test "every seed schema accepts an edit (load → mutate → validate)" do
      for schema <- @seed_schemas do
        name = schema["name"]
        %{title: title, content: content} = Map.fetch!(@sample_content_by_schema, name)

        assert {:ok, _} = Validation.validate(content, title, schema)

        edited_content = Map.put(content, "edited_at", "2026-04-25T00:00:00Z")
        edited_title = title <> " (edited)"

        validated = Validation.validate(edited_content, edited_title, schema)

        assert match?({:ok, ^edited_content}, validated),
               "edit round-trip failed for seed schema '#{name}'; got: #{inspect(validated)}"
      end
    end

    # NOTE: full create_document/upsert_document DB round-trip is exercised
    # by the existing envelope_test.exs / errors_test.exs suite, which calls
    # Content.validate_document/4 internally. Adding another DataCase here
    # would duplicate that coverage; the spec's "if no clean upsert API yet,
    # validate→change→validate" fallback is what ships above.
  end

  describe "flat_mode — required/min/max/pattern (v1 behaviour preserved)" do
    setup do
      schema = %{
        "fields" => [
          %{"name" => "title", "type" => "string", "validation" => %{"required" => true}},
          %{
            "name" => "slug",
            "type" => "slug",
            "validation" => %{
              "required" => true,
              "min" => 3,
              "max" => 20,
              "pattern" => "^[a-z-]+$"
            }
          },
          %{"name" => "summary", "type" => "text"}
        ]
      }

      {:ok, schema: schema}
    end

    test "valid content returns :ok", %{schema: schema} do
      assert {:ok, _} = Validation.validate(%{"slug" => "hello"}, "Hello", schema)
    end

    test "missing required title fails", %{schema: schema} do
      assert {:error, %{"title" => ["Required"]}} =
               Validation.validate(%{"slug" => "hello"}, "", schema)
    end

    test "min/max/pattern surface as v1 strings", %{schema: schema} do
      {:error, errors} = Validation.validate(%{"slug" => "AB"}, "Hello", schema)
      msgs = Map.fetch!(errors, "slug")
      assert "Must be at least 3 characters" in msgs
      assert "Does not match required format" in msgs
    end

    test "a pattern rule ^a with invert true refuses abc and passes xyz" do
      for rule <- [
            %{"pattern" => "^a", "invert" => true},
            %{"pattern" => "^a", "options" => %{"invert" => true}}
          ] do
        schema = %{"fields" => [%{"name" => "code", "type" => "string", "validation" => rule}]}

        assert {:error, %{"code" => ["Does not match required format"]}} =
                 Validation.validate(%{"code" => "abc"}, "T", schema)

        assert {:ok, _} = Validation.validate(%{"code" => "xyz"}, "T", schema)
      end
    end
  end

  # ─── v2 recursion — composite ─────────────────────────────────────────────

  describe "v2 recursion — composite" do
    test "valid 2-level nested composite passes" do
      schema = %{
        "fields" => [
          %{
            "name" => "address",
            "type" => "composite",
            "fields" => [
              %{"name" => "street", "type" => "string"},
              %{
                "name" => "city",
                "type" => "composite",
                "fields" => [
                  %{"name" => "code", "type" => "string"},
                  %{"name" => "name", "type" => "string"}
                ]
              }
            ]
          }
        ]
      }

      content = %{
        "address" => %{
          "street" => "Main 1",
          "city" => %{"code" => "0150", "name" => "Oslo"}
        }
      }

      assert {:ok, ^content} = Validation.validate(content, nil, schema)
    end

    test "missing required nested string fails with the right path" do
      schema = %{
        "fields" => [
          %{
            "name" => "address",
            "type" => "composite",
            "fields" => [
              %{
                "name" => "city",
                "type" => "composite",
                "fields" => [
                  %{
                    "name" => "code",
                    "type" => "string",
                    "validation" => %{"required" => true}
                  }
                ]
              }
            ]
          }
        ]
      }

      content = %{"address" => %{"city" => %{}}}

      assert {:error, %{"address" => msgs}} = Validation.validate(content, nil, schema)
      assert Enum.any?(msgs, &String.contains?(&1, "/address/city/code"))
      assert Enum.any?(msgs, &String.contains?(&1, "Required"))
    end
  end

  # ─── v2 recursion — arrayOf ───────────────────────────────────────────────

  describe "v2 recursion — arrayOf" do
    test "arrayOf composites — valid passes" do
      schema = array_of_contributors_schema()

      content = %{
        "contributors" => [
          %{"role" => "author", "name" => "A"},
          %{"role" => "translator", "name" => "B"},
          %{"role" => "narrator", "name" => "C"}
        ]
      }

      assert {:ok, ^content} = Validation.validate(content, nil, schema)
    end

    test "bad element at index 2 fails with /contributors/2/role path" do
      schema = array_of_contributors_schema()

      content = %{
        "contributors" => [
          %{"role" => "author", "name" => "A"},
          %{"role" => "translator", "name" => "B"},
          # index 2 — missing required `role`
          %{"name" => "C"}
        ]
      }

      assert {:error, %{"contributors" => msgs}} = Validation.validate(content, nil, schema)
      assert Enum.any?(msgs, &String.contains?(&1, "/contributors/2/role"))
      assert Enum.any?(msgs, &String.contains?(&1, "Required"))
    end

    defp array_of_contributors_schema do
      %{
        "fields" => [
          %{
            "name" => "contributors",
            "type" => "arrayOf",
            "ordered" => true,
            "of" => %{
              "type" => "composite",
              "fields" => [
                %{
                  "name" => "role",
                  "type" => "string",
                  "validation" => %{"required" => true}
                },
                %{"name" => "name", "type" => "string"}
              ]
            }
          }
        ]
      }
    end
  end

  describe "required array members" do
    test "reference placeholders fail at their row paths" do
      content = %{
        "authors" => [
          %{"_key" => "a", "_type" => "reference"},
          %{"_key" => "b", "_ref" => "", "_weak" => true},
          %{"_key" => "c", "_weak" => true}
        ]
      }

      messages = ["/authors/0: Required", "/authors/1: Required", "/authors/2: Required"]

      assert {:error, %{"authors" => ^messages}} =
               Validation.validate(content, nil, required_references_schema())
    end

    test "a required reference map needs a target even with no keys or with weak metadata" do
      content = %{
        "authors" => [%{}, %{"_weak" => true, "_strengthenOnPublish" => %{"type" => "author"}}]
      }

      assert {:error, %{"authors" => ["/authors/0: Required", "/authors/1: Required"]}} =
               Validation.validate(content, nil, required_references_schema())
    end

    test "a required reference field needs a target" do
      schema = %{
        "fields" => [
          %{"name" => "author", "type" => "reference", "validation" => %{"required" => true}}
        ]
      }

      assert {:error, %{"author" => ["Required"]}} =
               Validation.validate(%{"author" => %{}}, nil, schema)
    end

    test "a filled reference and a legacy bare ID satisfy the rule" do
      content = %{
        "authors" => [
          %{"_key" => "a", "_type" => "reference", "_ref" => "author-1", "_weak" => true},
          "author-2"
        ]
      }

      assert {:ok, ^content} = Validation.validate(content, nil, required_references_schema())
    end

    test "keyed composite rows with optional fields satisfy the rule" do
      composite = %{
        "type" => "composite",
        "validation" => %{"required" => true},
        "fields" => [%{"name" => "text", "type" => "string"}]
      }

      for {of, row} <- [
            {composite, %{"_key" => "a"}},
            {[Map.put(composite, "name", "note")], %{"_key" => "a", "_type" => "note"}}
          ] do
        schema = %{"fields" => [%{"name" => "notes", "type" => "arrayOf", "of" => of}]}
        content = %{"notes" => [row]}

        assert {:ok, ^content} = Validation.validate(content, nil, schema)
      end
    end

    defp required_references_schema do
      %{
        "fields" => [
          %{
            "name" => "authors",
            "type" => "arrayOf",
            "of" => %{
              "type" => "reference",
              "refType" => "author",
              "validation" => %{"required" => true}
            }
          }
        ]
      }
    end
  end

  describe "v2 recursion — arrayOf with several named member types (task-b3ebbd3ab1575e2a)" do
    test "an item matching its declared _type's own shape passes" do
      schema = links_schema()

      content = %{
        "links" => [
          %{"_type" => "externalLink", "url" => "https://example.com"},
          %{"_type" => "docLink", "ref" => "post-1"}
        ]
      }

      assert {:ok, ^content} = Validation.validate(content, nil, schema)
    end

    test "an item failing its OWN _type's required field is refused at its index" do
      schema = links_schema()

      content = %{
        "links" => [
          # externalLink requires "url" — missing here
          %{"_type" => "externalLink"}
        ]
      }

      assert {:error, %{"links" => msgs}} = Validation.validate(content, nil, schema)
      assert Enum.any?(msgs, &String.contains?(&1, "/links/0/url"))
    end

    test "an item naming an undeclared _type is refused" do
      schema = links_schema()
      content = %{"links" => [%{"_type" => "galleryBlock", "url" => "x"}]}

      assert {:error, %{"links" => msgs}} = Validation.validate(content, nil, schema)
      assert Enum.any?(msgs, &String.contains?(&1, "galleryBlock"))
    end

    test "an item with no _type at all is refused" do
      schema = links_schema()
      content = %{"links" => [%{"url" => "https://example.com"}]}

      assert {:error, %{"links" => msgs}} = Validation.validate(content, nil, schema)
      assert Enum.any?(msgs, &String.contains?(&1, "_type"))
    end

    defp links_schema do
      %{
        "fields" => [
          %{
            "name" => "links",
            "type" => "arrayOf",
            "of" => [
              %{
                "name" => "externalLink",
                "type" => "composite",
                "fields" => [
                  %{"name" => "url", "type" => "string", "validation" => %{"required" => true}}
                ]
              },
              %{
                "name" => "docLink",
                "type" => "composite",
                "fields" => [
                  %{"name" => "ref", "type" => "string", "validation" => %{"required" => true}}
                ]
              }
            ]
          }
        ]
      }
    end
  end

  describe "v2 recursion — composite-inside-array-inside-composite" do
    test "nested cross-field path is built correctly" do
      schema = %{
        "fields" => [
          %{
            "name" => "book",
            "type" => "composite",
            "fields" => [
              %{
                "name" => "contributors",
                "type" => "arrayOf",
                "of" => %{
                  "type" => "composite",
                  "fields" => [
                    %{
                      "name" => "address",
                      "type" => "composite",
                      "fields" => [
                        %{
                          "name" => "city",
                          "type" => "string",
                          "validation" => %{"required" => true}
                        }
                      ]
                    }
                  ]
                }
              }
            ]
          }
        ]
      }

      content = %{
        "book" => %{
          "contributors" => [
            %{"address" => %{"city" => "Oslo"}},
            # index 1 — missing city
            %{"address" => %{}}
          ]
        }
      }

      assert {:error, %{"book" => msgs}} = Validation.validate(content, nil, schema)
      assert Enum.any?(msgs, &String.contains?(&1, "/book/contributors/1/address/city"))
    end
  end

  # ─── v2 — codelist ────────────────────────────────────────────────────────

  describe "v2 — codelist (shape only; no registry membership)" do
    setup do
      schema = %{
        "fields" => [
          %{
            "name" => "lang",
            "type" => "codelist",
            "codelistId" => "onixedit:language",
            "version" => 73,
            "validation" => %{"required" => true}
          }
        ]
      }

      {:ok, schema: schema}
    end

    test "valid code passes", %{schema: schema} do
      assert {:ok, _} = Validation.validate(%{"lang" => "nob"}, nil, schema)
    end

    test "whitespace in code fails", %{schema: schema} do
      assert {:error, %{"lang" => msgs}} = Validation.validate(%{"lang" => "no b"}, nil, schema)

      assert Enum.any?(msgs, &String.contains?(&1, "whitespace"))
    end

    test "missing required code fails", %{schema: schema} do
      assert {:error, %{"lang" => msgs}} = Validation.validate(%{}, nil, schema)
      assert Enum.any?(msgs, &(&1 == "Required"))
    end

    # Codelist registry membership is checked at the rendering layer (W2.4
    # typeahead) and the cross-field DSL (Phase 3). The validator never
    # calls the registry — proven by this NOT failing on a bogus code.
    test "unknown but well-shaped code passes (no registry call)", %{schema: schema} do
      assert {:ok, _} = Validation.validate(%{"lang" => "bogus-but-shaped-fine"}, nil, schema)
    end
  end

  # ─── v2 — localizedText (fallbackChain is rendering's concern) ────────────

  describe "v2 — localizedText" do
    test "valid map of language → string passes" do
      schema = %{
        "fields" => [
          %{
            "name" => "title",
            "type" => "localizedText",
            "languages" => ["nob", "eng"],
            "format" => "plain",
            "fallbackChain" => ["nob", "eng", "first-non-empty"]
          }
        ]
      }

      content = %{"title" => %{"nob" => "Hei", "eng" => "Hi"}}
      assert {:ok, ^content} = Validation.validate(content, nil, schema)
    end

    # Warning-severity surfacing of missing primary translation lives in
    # W2.4 (rendering) + Phase 3 (DSL). Validator is shape-only — must NOT
    # raise or error on a missing primary.
    test "missing primary fallback language does not raise (rendering's concern)" do
      schema = %{
        "fields" => [
          %{
            "name" => "title",
            "type" => "localizedText",
            "languages" => ["nob", "eng"],
            "fallbackChain" => ["nob", "eng", "first-non-empty"]
          }
        ]
      }

      content = %{"title" => %{"eng" => "Hi"}}
      assert {:ok, ^content} = Validation.validate(content, nil, schema)
    end

    test "language outside declared set fails" do
      schema = %{
        "fields" => [
          %{
            "name" => "blurb",
            "type" => "localizedText",
            "languages" => ["nob", "eng"]
          }
        ]
      }

      content = %{"blurb" => %{"swe" => "Hej"}}
      assert {:error, %{"blurb" => msgs}} = Validation.validate(content, nil, schema)
      assert Enum.any?(msgs, &String.contains?(&1, "swe"))
    end
  end

  # ─── Phase 3 hand-off — top-level validations slot is inert ───────────────

  describe "v2 — validations slot (Phase 3 hand-off)" do
    test "validates_validations_slot_is_inert_in_phase_0" do
      schema = %{
        "fields" => [
          %{"name" => "isbn", "type" => "string"}
        ],
        # The cross-field rule evaluator ships in Phase 3. This rule MUST be
        # ignored here — even if the content would violate it, we return :ok.
        "validations" => [
          %{
            "name" => "isbn-required-when-published",
            "severity" => "error",
            "message" => "should never fire in Phase 0",
            "when" => %{"path" => "/status", "op" => "eq", "value" => "published"},
            "then" => %{"path" => "/isbn", "op" => "nonempty"}
          }
        ]
      }

      # Content that would violate the rule if Phase 3 were live.
      content = %{"isbn" => ""}

      assert {:ok, ^content} = Validation.validate(content, "any title", schema)
    end
  end

  # ─── v2 — required falsy values (boolean=false / number=0) ─────────────────

  describe "v2 — required boolean=false / number=0 are present, not missing" do
    # A schema is v2 the moment it declares one composite/arrayOf/codelist/
    # localizedText field. The `meta` composite below trips flat_mode?==false so
    # the recursive path runs. `Map.get || Map.get` collapsed the only two
    # Elixir falsy values (nil, false) — and JSON `0` after the `||` on a later
    # site — to nil, so a required boolean=false or number=0 wrongly read as
    # absent and check_required rejected it.
    test "required top-level boolean=false and number=0 save through v2" do
      schema = %{
        "fields" => [
          %{
            "name" => "agreed",
            "type" => "boolean",
            "validation" => %{"required" => true}
          },
          %{
            "name" => "count",
            "type" => "number",
            "validation" => %{"required" => true}
          },
          # Presence of a composite field forces the v2 recursive path.
          %{
            "name" => "meta",
            "type" => "composite",
            "fields" => [%{"name" => "note", "type" => "string"}]
          }
        ]
      }

      content = %{"agreed" => false, "count" => 0, "meta" => %{"note" => "ok"}}

      assert {:ok, ^content} = Validation.validate(content, nil, schema)
    end

    test "required composite child boolean=false is present, not missing" do
      schema = %{
        "fields" => [
          %{
            "name" => "flags",
            "type" => "composite",
            "fields" => [
              %{
                "name" => "enabled",
                "type" => "boolean",
                "validation" => %{"required" => true}
              }
            ]
          }
        ]
      }

      content = %{"flags" => %{"enabled" => false}}

      assert {:ok, ^content} = Validation.validate(content, nil, schema)
    end
  end

  # ─── v2 — numeric min/max on NUMBER leaves (write-path validation gap) ─────

  describe "v2 — numeric min/max on number leaves" do
    # A composite field forces the v2 recursive path. The `priority` number
    # leaf carries `min`/`max` rules. On the flat_mode path these are
    # is_binary-guarded no-ops (they measure String.length); the v2 primitive
    # walker enforces them as a *numeric* bound.
    defp number_bounds_schema do
      %{
        "fields" => [
          %{
            "name" => "priority",
            "type" => "number",
            "validation" => %{"min" => 1, "max" => 5}
          },
          %{
            "name" => "meta",
            "type" => "composite",
            "fields" => [%{"name" => "note", "type" => "string"}]
          }
        ]
      }
    end

    test "in-range number passes" do
      content = %{"priority" => 3, "meta" => %{"note" => "ok"}}
      assert {:ok, ^content} = Validation.validate(content, nil, number_bounds_schema())
    end

    test "boundary values (min and max) pass" do
      for v <- [1, 5] do
        content = %{"priority" => v, "meta" => %{"note" => "ok"}}
        assert {:ok, ^content} = Validation.validate(content, nil, number_bounds_schema())
      end
    end

    test "below min is rejected" do
      content = %{"priority" => 0, "meta" => %{"note" => "ok"}}

      assert {:error, %{"priority" => msgs}} =
               Validation.validate(content, nil, number_bounds_schema())

      assert Enum.any?(msgs, &String.contains?(&1, "at least 1"))
    end

    test "above max is rejected" do
      content = %{"priority" => 9, "meta" => %{"note" => "ok"}}

      assert {:error, %{"priority" => msgs}} =
               Validation.validate(content, nil, number_bounds_schema())

      assert Enum.any?(msgs, &String.contains?(&1, "at most 5"))
    end

    test "float bounds are honored" do
      schema = %{
        "fields" => [
          %{"name" => "ratio", "type" => "number", "validation" => %{"min" => 0.5, "max" => 1.5}},
          %{
            "name" => "meta",
            "type" => "composite",
            "fields" => [%{"name" => "n", "type" => "string"}]
          }
        ]
      }

      assert {:error, %{"ratio" => _}} =
               Validation.validate(%{"ratio" => 0.1, "meta" => %{"n" => "x"}}, nil, schema)

      assert {:ok, _} =
               Validation.validate(%{"ratio" => 1.0, "meta" => %{"n" => "x"}}, nil, schema)
    end
  end

  # ─── v2 — Sanity's other number rules ──────────────────────────────────────

  describe "v2 — positive, negative, greaterThan, lessThan, precision" do
    # The `meta` composite makes the schema v2, where number rules run.
    defp number_rule_schema(rule) do
      %{
        "fields" => [
          %{"name" => "n", "type" => "number", "validation" => rule},
          %{
            "name" => "meta",
            "type" => "composite",
            "fields" => [%{"name" => "note", "type" => "string"}]
          }
        ]
      }
    end

    defp number_codes(value, rule, level \\ :errors) do
      %{"n" => value, "meta" => %{"note" => "ok"}}
      |> Validation.check_findings(nil, number_rule_schema(rule))
      |> Map.fetch!(level)
      |> Enum.map(& &1.code)
    end

    test "a write of -5 to a positive field is refused" do
      content = %{"n" => -5, "meta" => %{"note" => "ok"}}

      assert {:error, %{"n" => msgs}} =
               Validation.validate(content, nil, number_rule_schema(%{"positive" => true}))

      assert Enum.any?(msgs, &String.contains?(&1, "Must be a positive number"))
    end

    test "positive flags -1, passes 0 and 1 (Sanity's positive() is min(0))" do
      assert number_codes(-1, %{"positive" => true}) == [:number_not_positive]
      assert number_codes(0, %{"positive" => true}) == []
      assert number_codes(1, %{"positive" => true}) == []
    end

    test "negative flags 0 and 1, passes -1" do
      assert number_codes(0, %{"negative" => true}) == [:number_not_negative]
      assert number_codes(1, %{"negative" => true}) == [:number_not_negative]
      assert number_codes(-1, %{"negative" => true}) == []
    end

    test "greaterThan and lessThan are strict" do
      assert number_codes(5, %{"greaterThan" => 5}) == [:number_not_greater_than]
      assert number_codes(5.01, %{"greaterThan" => 5}) == []
      assert number_codes(10, %{"lessThan" => 10}) == [:number_not_less_than]
      assert number_codes(9.99, %{"lessThan" => 10}) == []
    end

    test "precision 2 flags 1.234, passes 1.23, 1.0 and 7" do
      assert number_codes(1.234, %{"precision" => 2}) == [:number_too_precise]
      assert number_codes(0.00001, %{"precision" => 2}) == [:number_too_precise]

      for ok <- [1.23, 1.0, 7] do
        assert number_codes(ok, %{"precision" => 2}) == []
      end
    end

    test "level warning lands in warnings, not errors" do
      rule = %{"positive" => true, "level" => "warning"}
      assert number_codes(-1, rule) == []
      assert number_codes(-1, rule, :warnings) == [:number_not_positive]
    end

    test "a message override replaces the wording" do
      rule = %{"lessThan" => 3, "message" => "Too many"}
      content = %{"n" => 4, "meta" => %{"note" => "ok"}}

      assert [%{code: :custom, message: "Too many"}] =
               Validation.check_findings(content, nil, number_rule_schema(rule)).errors
    end

    test "the schema check does not call these keys unknown" do
      rule = %{
        "positive" => true,
        "negative" => true,
        "greaterThan" => 1,
        "lessThan" => 9,
        "precision" => 2
      }

      assert Barkpark.Content.SchemaUnknownKeys.unknown(number_rule_schema(rule)) == []
    end
  end

  describe "v2 — exact length, uppercase, lowercase" do
    # The `meta` composite makes the schema v2.
    defp string_rule_schema(rule) do
      %{
        "fields" => [
          %{"name" => "s", "type" => "string", "validation" => rule},
          %{
            "name" => "tags",
            "type" => "arrayOf",
            "validation" => rule,
            "of" => %{"type" => "string"}
          },
          %{
            "name" => "meta",
            "type" => "composite",
            "fields" => [%{"name" => "note", "type" => "string"}]
          }
        ]
      }
    end

    defp rule_findings(content, rule, level \\ :errors) do
      content
      |> Map.put("meta", %{"note" => "ok"})
      |> Validation.check_findings(nil, string_rule_schema(rule))
      |> Map.fetch!(level)
    end

    defp rule_codes(content, rule, level \\ :errors),
      do: content |> rule_findings(rule, level) |> Enum.map(& &1.code)

    test "length 5 flags abcd and abcdef, passes abcde" do
      assert [%{code: :string_wrong_length, params: %{length: 5}, path: "/s"}] =
               rule_findings(%{"s" => "abcd"}, %{"length" => 5})

      assert rule_codes(%{"s" => "abcdef"}, %{"length" => 5}) == [:string_wrong_length]
      assert rule_codes(%{"s" => "abcde"}, %{"length" => 5}) == []
    end

    test "a write of 4 characters to a length 5 field is refused" do
      content = %{"s" => "abcd", "meta" => %{"note" => "ok"}}

      assert {:error, %{"s" => msgs}} =
               Validation.validate(content, nil, string_rule_schema(%{"length" => 5}))

      assert Enum.any?(msgs, &String.contains?(&1, "Must be exactly 5 characters"))
    end

    test "length 5 flags a 4-item array, passes 5 items" do
      assert [%{code: :list_wrong_length, params: %{length: 5}, path: "/tags"}] =
               rule_findings(%{"tags" => ~w(a b c d)}, %{"length" => 5})

      assert rule_codes(%{"tags" => ~w(a b c d e)}, %{"length" => 5}) == []
    end

    test "uppercase flags Abc, passes ABC-1" do
      assert rule_codes(%{"s" => "Abc"}, %{"uppercase" => true}) == [:string_not_uppercase]
      assert rule_codes(%{"s" => "ABC-1"}, %{"uppercase" => true}) == []
    end

    test "lowercase flags abC, passes abc-1" do
      assert rule_codes(%{"s" => "abC"}, %{"lowercase" => true}) == [:string_not_lowercase]
      assert rule_codes(%{"s" => "abc-1"}, %{"lowercase" => true}) == []
    end

    test "level info lands in warnings, not errors" do
      rule = %{"length" => 5, "uppercase" => true, "level" => "info"}
      assert rule_codes(%{"s" => "abcd"}, rule) == []

      assert rule_codes(%{"s" => "abcd"}, rule, :warnings) ==
               [:string_wrong_length, :string_not_uppercase]
    end

    test "a message override replaces the wording" do
      rule = %{"length" => 5, "message" => "Five letters"}

      assert [%{code: :custom, message: "Five letters"}] = rule_findings(%{"s" => "abcd"}, rule)
    end

    test "a non-integer length is a no-op" do
      for len <- ["5", 5.0, nil] do
        assert rule_codes(%{"s" => "abcd", "tags" => ~w(a)}, %{"length" => len}) == []
      end
    end

    test "the schema check does not call these keys unknown" do
      rule = %{"length" => 5, "uppercase" => true, "lowercase" => true}
      assert Barkpark.Content.SchemaUnknownKeys.unknown(string_rule_schema(rule)) == []
    end
  end

  # ─── v2 — text in a number field is a finding, not a silent string ────────

  describe "v2 — a number leaf holding a non-number" do
    defp number_kind_schema do
      %{
        "fields" => [
          %{"name" => "priority", "type" => "number"},
          %{"name" => "count", "type" => "integer"},
          %{
            "name" => "meta",
            "type" => "composite",
            "fields" => [%{"name" => "note", "type" => "string"}]
          }
        ]
      }
    end

    test "a number field holding abc gives a not_a_number finding" do
      content = %{"priority" => "abc", "meta" => %{"note" => "ok"}}

      assert %{errors: errors} = Validation.check_findings(content, nil, number_kind_schema())

      assert [%{code: :not_a_number, params: %{expected: "number"}}] =
               Enum.filter(errors, &(&1.path == "/priority"))

      assert {:error, %{"priority" => [_]}} =
               Validation.validate(content, nil, number_kind_schema())
    end

    test "an integer field holding a fraction gives a not_a_number finding" do
      content = %{"count" => 1.5, "meta" => %{"note" => "ok"}}

      assert %{errors: [%{path: "/count", code: :not_a_number}]} =
               Validation.check_findings(content, nil, number_kind_schema())
    end

    test "numbers, whole numbers and unset values pass" do
      for content <- [%{"priority" => 2.5, "count" => 3}, %{"priority" => nil, "count" => nil}] do
        content = Map.put(content, "meta", %{"note" => "ok"})
        assert {:ok, ^content} = Validation.validate(content, nil, number_kind_schema())
      end
    end

    test "a cleared number or integer field (\"\") gives no finding" do
      content = %{"priority" => "", "count" => "", "meta" => %{"note" => "ok"}}

      assert %{errors: [], warnings: []} =
               Validation.check_findings(content, nil, number_kind_schema())

      assert {:ok, ^content} = Validation.validate(content, nil, number_kind_schema())
    end
  end

  # ─── malformed rule value is a no-op, not a reject-all (both paths) ────────

  describe "malformed validation rule is a no-op" do
    # `"min": null` (or a JSON string) used to make `String.length(v) < min`
    # fire via Elixir term ordering (number < atom/binary is always true), so a
    # string field rejected ALL content with a confusing 422. The `is_number`
    # guard makes a mistyped rule inert. Non-tightening on both paths.
    test "flat_mode: null min does not reject valid content" do
      schema = %{
        "fields" => [
          %{"name" => "title", "type" => "string", "validation" => %{"min" => nil}}
        ]
      }

      assert {:ok, _} = Validation.validate(%{}, "Hello", schema)
    end

    test "flat_mode: string min/max and non-string pattern are inert" do
      schema = %{
        "fields" => [
          %{
            "name" => "title",
            "type" => "string",
            "validation" => %{"min" => "3", "max" => "10", "pattern" => 42}
          }
        ]
      }

      assert {:ok, _} = Validation.validate(%{}, "Hello", schema)
    end

    test "v2 primitive: null min does not reject valid content" do
      schema = %{
        "fields" => [
          %{"name" => "code", "type" => "string", "validation" => %{"min" => nil}},
          %{
            "name" => "meta",
            "type" => "composite",
            "fields" => [%{"name" => "n", "type" => "string"}]
          }
        ]
      }

      content = %{"code" => "x", "meta" => %{"n" => "ok"}}
      assert {:ok, ^content} = Validation.validate(content, nil, schema)
    end
  end

  # ─── v2 parse-failure logs a warning before falling back ──────────────────

  describe "v2 parse-failure fallback is observable" do
    test "a v2-shaped schema that fails to parse logs a warning" do
      # A codelist field with no `codelistId` fails SchemaDefinition.parse, so
      # flat?/1 returns false (v2 path), and validate_v2 hits the {:error, _}
      # fallback. That silently disables composite/arrayOf/localizedText checks
      # — so it must be logged.
      schema = %{
        "fields" => [
          %{"name" => "lang", "type" => "codelist"}
        ]
      }

      log =
        capture_log(fn ->
          assert {:ok, _} = Validation.validate(%{"lang" => "nob"}, nil, schema)
        end)

      assert log =~ "falling back to flat_mode"
    end
  end

  # ─── authoring-excellence: weighted-tags schema spine (D16) ───────────────
  #
  # Adding `tags` (arrayOf-of-composite) to paper.json flips the PAPER schema
  # flat_mode → v2 for the FIRST time (the task schema was already v2 via
  # `labels`). These lock two invariants:
  #   1. representative legacy paper content still validates on the v2 path
  #      (the flip does not break existing papers), and
  #   2. the composite member leaves DO validate (pattern + numeric bounds)
  #      with JSON-Pointer error paths — the schema half of the label wall.
  # Array-length and cross-member rules remain DSL-inexpressible and belong to
  # Barkpark.Content.LabelSpine (see label_spine_test.exs).
  describe "authoring-excellence — paper schema flat_mode → v2 parity" do
    # The live paper schema, read from the same file bulldocs registers.
    defp paper_schema do
      Path.expand("../../../priv/plugins/bulldocs/schemas/paper.json", __DIR__)
      |> File.read!()
      |> Jason.decode!()
    end

    test "the paper schema is now v2 (the tags composite flips flat_mode)" do
      refute SchemaDefinition.flat?(paper_schema())
    end

    test "representative legacy paper content still passes v2 validation" do
      # A pre-weighted-tags paper: no `description`, no `tags`. Neither is
      # required at the top level, so the flip must not reject it.
      legacy = %{
        "event_type" => "digest",
        "source_doc" => "some-source",
        "goal_id" => "g-42",
        "related" => ["other-paper"]
      }

      assert {:ok, ^legacy} = Validation.validate(legacy, "A Legacy Paper", paper_schema())
    end

    test "well-formed weighted tags pass v2 validation" do
      content = %{
        "description" => "A paper about note-taking.",
        "tags" => [
          %{"tag" => "obsidian", "strength" => 80, "rationale" => "Central topic."},
          %{"tag" => "search", "strength" => 45, "rationale" => "Secondary topic."}
        ]
      }

      assert {:ok, ^content} = Validation.validate(content, "Tagged Paper", paper_schema())
    end

    test "member leaf: a tag violating ^[a-z0-9-]+$ fails with a JSON-Pointer path" do
      content = %{
        "tags" => [
          %{"tag" => "ok-tag", "strength" => 50, "rationale" => "fine"},
          # index 1 — uppercase + bang violate the pattern
          %{"tag" => "Bad!", "strength" => 40, "rationale" => "fine"}
        ]
      }

      assert {:error, %{"tags" => msgs}} = Validation.validate(content, nil, paper_schema())
      assert Enum.any?(msgs, &String.contains?(&1, "/tags/1/tag"))
    end

    test "member leaf: a strength above the numeric max fails with a JSON-Pointer path" do
      content = %{
        "tags" => [
          %{"tag" => "obsidian", "strength" => 101, "rationale" => "over the ceiling"}
        ]
      }

      assert {:error, %{"tags" => msgs}} = Validation.validate(content, nil, paper_schema())
      assert Enum.any?(msgs, &String.contains?(&1, "/tags/0/strength"))
      assert Enum.any?(msgs, &String.contains?(&1, "at most 100"))
    end

    test "member leaf: a missing required rationale fails with a JSON-Pointer path" do
      content = %{
        "tags" => [
          %{"tag" => "obsidian", "strength" => 80}
        ]
      }

      assert {:error, %{"tags" => msgs}} = Validation.validate(content, nil, paper_schema())
      assert Enum.any?(msgs, &String.contains?(&1, "/tags/0/rationale"))
      assert Enum.any?(msgs, &String.contains?(&1, "Required"))
    end
  end
end

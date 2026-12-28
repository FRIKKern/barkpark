defmodule BarkparkWeb.PublishFindingsTest do
  @moduledoc """
  A publish refused by the type's field rules lists each error in `findings`,
  as a refused save does (task-e9084f271efa4439): the same entries, in the same
  order, for the same content. `code`, `message`, `hint` and `details` are what
  they were.

  A finding at a field the caller may not read is left out of the list.
  """
  # @impacted-by lib/barkpark/content/lifecycle.ex
  # @impacted-by lib/barkpark/content/validation.ex
  # @impacted-by lib/barkpark/content/validation/
  # @impacted-by lib/barkpark/content/envelope.ex
  # @impacted-by lib/barkpark/content/writer.ex
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Content.Validation
  alias BarkparkWeb.PublishReviewTestHelpers

  @too_long String.duplicate("x", 81)

  setup do
    n = System.unique_integer([:positive])
    dataset = "pubfind_#{n}"

    previous = Application.get_env(:barkpark, Validation, [])
    on_exit(fn -> Application.put_env(:barkpark, Validation, previous) end)

    ws = Tenancy.get_default_workspace()
    proj = Tenancy.get_default_project()
    {:ok, _} = Tenancy.create_dataset(proj, %{slug: dataset, name: dataset})

    ctx = %{
      n: n,
      dataset: dataset,
      ws: ws,
      proj: proj,
      scope: [workspace_id: ws.id, project_id: proj.id],
      type: "pubfind_page_#{n}"
    }

    enforce(ctx, false)
    schema!(ctx, ctx.type, page_fields())

    {:ok,
     Map.merge(ctx, %{
       admin: token!(ctx, "admin", ~w(read write admin)),
       writer: token!(ctx, "writer", ~w(read write publish))
     })}
  end

  defp page_fields do
    [
      %{"name" => "title", "type" => "string"},
      %{"name" => "summary", "type" => "string", "validation" => %{"required" => true}},
      %{"name" => "code", "type" => "string", "validation" => %{"pattern" => "^[A-Z]+$"}},
      %{
        "name" => "sections",
        "type" => "arrayOf",
        "of" => %{
          "type" => "composite",
          "fields" => [
            %{"name" => "title", "type" => "string", "validation" => %{"max" => 80}},
            %{
              "name" => "note",
              "type" => "string",
              "private" => true,
              "validation" => %{"max" => 5}
            }
          ]
        }
      },
      %{
        "name" => "body",
        "type" => "richText",
        "editor" => "blocks",
        "blocks" => %{
          "of" => [
            %{
              "name" => "callout",
              "fields" => [%{"name" => "text", "type" => "text", "validation" => %{"max" => 10}}]
            }
          ]
        }
      },
      %{"name" => "secret", "type" => "string", "private" => true, "validation" => %{"max" => 5}}
    ]
  end

  defp schema!(ctx, name, fields) do
    {:ok, _} =
      Content.upsert_schema(
        %{"name" => name, "title" => "Page", "visibility" => "public", "fields" => fields},
        ctx.dataset,
        ctx.scope
      )

    name
  end

  defp token!(ctx, label, perms) do
    raw = "pubfind-#{label}-#{ctx.n}"
    {:ok, _} = Auth.create_token(raw, label, ctx.dataset, perms, ctx.ws.id)
    raw
  end

  # A dataset that enforces its schema refuses a save; one that does not lets
  # the broken draft be stored, and its publish is refused either way.
  defp enforce(ctx, on?) do
    datasets = if on?, do: [ctx.dataset], else: []
    Application.put_env(:barkpark, Validation, enforce_datasets: datasets)
  end

  defp post_json(token, path, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(body))
  end

  defp mutate(ctx, token, mutations),
    do: post_json(token, "/v1/data/mutate/#{ctx.dataset}", %{"mutations" => mutations})

  defp doc(ctx, id, content),
    do: Map.merge(%{"_id" => id, "_type" => ctx.type, "title" => "Page"}, content)

  defp draft!(ctx, id, content, token \\ nil) do
    resp = mutate(ctx, token || ctx.admin, [%{"createOrReplace" => doc(ctx, id, content)}])
    assert resp.status == 200, resp.resp_body
  end

  defp publish(ctx, id, token \\ nil) do
    token = token || ctx.admin
    op = PublishReviewTestHelpers.approve_token(token, ctx.dataset, id, ctx.type)
    mutate(ctx, token, [%{"publish" => op}])
  end

  defp refused(resp) do
    assert resp.status == 422, resp.resp_body
    error = json_response(resp, 422)["error"]
    assert error["code"] == "validation_failed"
    error
  end

  # The refusal of a publish of `content`, stored as a draft first.
  defp refused_publish(ctx, content) do
    id = "publish-#{System.unique_integer([:positive])}"
    draft!(ctx, id, content)
    enforce(ctx, true)
    error = ctx |> publish(id) |> refused()
    enforce(ctx, false)
    error
  end

  # The refusal of a save of the same content.
  defp refused_save(ctx, content) do
    enforce(ctx, true)
    id = "save-#{System.unique_integer([:positive])}"
    error = ctx |> mutate(ctx.admin, [%{"create" => doc(ctx, id, content)}]) |> refused()
    enforce(ctx, false)
    error
  end

  defp stored(ctx, id) do
    case Content.get_document(id, ctx.type, ctx.dataset, ctx.scope) do
      {:ok, %{doc_id: ^id} = doc} -> doc
      _ -> nil
    end
  end

  defp several do
    %{
      "code" => "lower",
      "sections" => [%{"_key" => "a", "title" => "Fine"}, %{"_key" => "b", "title" => @too_long}],
      "body" => [
        %{"type" => "paragraph", "content" => [%{"type" => "text", "text" => "hi"}]},
        %{"type" => "callout", "text" => "far too long for a callout"}
      ]
    }
  end

  @several_findings [
    %{"path" => "/summary", "message" => "Required", "code" => "required", "params" => %{}},
    %{
      "path" => "/code",
      "message" => "Does not match required format",
      "code" => "pattern_mismatch",
      "params" => %{}
    },
    %{
      "path" => "/sections/1/title",
      "message" => "/sections/1/title: Must be at most 80 characters",
      "code" => "string_too_long",
      "params" => %{"max" => 80}
    },
    %{
      "path" => "/body/1/text",
      "message" => "/body/1/text: Must be at most 10 characters",
      "code" => "string_too_long",
      "params" => %{"max" => 10}
    }
  ]

  @several_details %{
    "summary" => ["Required"],
    "code" => ["Does not match required format"],
    "sections" => ["/sections/1/title: Must be at most 80 characters"],
    "body" => ["/body/1/text: Must be at most 10 characters"]
  }

  test "a refused publish lists every error the way a refused save of the same content does",
       ctx do
    saved = refused_save(ctx, several())
    assert saved["findings"] == @several_findings

    published = refused_publish(ctx, several())
    assert published["findings"] == @several_findings
    assert Map.delete(published, "request_id") == Map.delete(saved, "request_id")
  end

  for {name, content, finding} <- [
        {"one error at the top level", %{"summary" => "ok", "code" => "lower"},
         Enum.at(@several_findings, 1)},
        {"a missing required field", %{}, Enum.at(@several_findings, 0)},
        {"a field inside a section",
         %{"summary" => "ok", "sections" => [%{"_key" => "a", "title" => @too_long}]},
         %{
           "path" => "/sections/0/title",
           "message" => "/sections/0/title: Must be at most 80 characters",
           "code" => "string_too_long",
           "params" => %{"max" => 80}
         }},
        {"a field inside a block",
         %{"summary" => "ok", "body" => [%{"type" => "callout", "text" => "far too long"}]},
         %{
           "path" => "/body/0/text",
           "message" => "/body/0/text: Must be at most 10 characters",
           "code" => "string_too_long",
           "params" => %{"max" => 10}
         }}
      ] do
    @content content
    @finding finding

    test "#{name}: the publish and the save name the same single finding", ctx do
      assert refused_publish(ctx, @content)["findings"] == [@finding]
      assert refused_save(ctx, @content)["findings"] == [@finding]
    end
  end

  test "the other keys of the refusal are unchanged", ctx do
    draft!(ctx, "old-fields", several())
    resp = publish(ctx, "old-fields")

    assert resp |> refused() |> Map.drop(["request_id", "findings"]) == %{
             "code" => "validation_failed",
             "message" => "document content failed schema validation",
             "hint" => "Fix the listed validation errors to match the schema, then resubmit.",
             "details" => @several_details
           }
  end

  test "a refused publish leaves the published version and the draft as they were", ctx do
    draft!(ctx, "live", %{"summary" => "First"})
    assert publish(ctx, "live").status == 200
    before = stored(ctx, "live")

    draft!(ctx, "live", %{"summary" => "Second", "code" => "lower"})
    draft = stored(ctx, "drafts.live")

    assert [%{"path" => "/code"}] = refused(publish(ctx, "live"))["findings"]

    assert stored(ctx, "live") == before
    assert stored(ctx, "drafts.live") == draft
  end

  describe "a field the caller may not read" do
    test "is left out of the findings, by path and by value", ctx do
      content = %{
        "summary" => "ok",
        "secret" => "hidden-secret-value",
        "sections" => [
          %{"_key" => "a", "title" => @too_long, "note" => "hidden-note-value"}
        ]
      }

      # Create and publish in one request, the one publish that needs no
      # review, so a caller who may not read the whole document gets here.
      [as_writer, as_admin] =
        for token <- [ctx.writer, ctx.admin] do
          id = "private-#{System.unique_integer([:positive])}"

          resp =
            mutate(ctx, token, [
              %{"create" => doc(ctx, id, content)},
              %{"publish" => %{"id" => id, "type" => ctx.type}}
            ])

          refute resp.resp_body =~ "hidden-"
          refused(resp)
        end

      paths = &Enum.map(&1["findings"], fn finding -> finding["path"] end)
      assert paths.(as_writer) == ["/sections/0/title"]
      assert paths.(as_admin) == ["/sections/0/title", "/sections/0/note", "/secret"]

      # `details` already named the fields, and still says what it said.
      assert as_writer["details"] == as_admin["details"]
    end

    test "is left out when it is missing from a reviewed draft too", ctx do
      ctx = %{ctx | type: "pubfind_key_#{ctx.n}"}
      required = %{"required" => true}

      schema!(ctx, ctx.type, [
        %{"name" => "title", "type" => "string"},
        %{"name" => "vault_key", "type" => "string", "private" => true, "validation" => required},
        %{"name" => "summary", "type" => "string", "validation" => required}
      ])

      draft!(ctx, "keyless", %{}, ctx.writer)

      as_writer = refused(publish(ctx, "keyless", ctx.writer))
      assert [%{"path" => "/summary", "code" => "required"}] = as_writer["findings"]
      refute Jason.encode!(as_writer["findings"]) =~ "vault_key"

      as_admin = refused(publish(ctx, "keyless"))
      assert Enum.map(as_admin["findings"], & &1["path"]) == ["/vault_key", "/summary"]
    end
  end

  describe "a direct publish on a dataset that enforces its schema" do
    setup ctx do
      {:ok, dated: "/w/#{ctx.ws.slug}/p/#{ctx.proj.slug}/v2025-02-19/data/mutate/#{ctx.dataset}"}
    end

    # The two ways to publish without a stored draft.
    defp direct(ctx, token, content) do
      row = doc(ctx, "direct-#{System.unique_integer([:positive])}", content)

      for {path, mutation} <- [
            {"/v1/data/mutate/#{ctx.dataset}", %{"createOrReplace" => row, "publish" => true}},
            {ctx.dated, %{"create" => row}}
          ],
          do: refused(post_json(token, path, %{"mutations" => [mutation]}))
    end

    test "lists only the fields the caller may read", ctx do
      content = %{
        "summary" => "ok",
        "secret" => "hidden-secret-value",
        "sections" => [%{"_key" => "a", "title" => @too_long, "note" => "hidden-note-value"}]
      }

      enforce(ctx, true)

      for {as_writer, as_admin} <-
            Enum.zip(direct(ctx, ctx.writer, content), direct(ctx, ctx.admin, content)) do
        assert Enum.map(as_writer["findings"], & &1["path"]) == ["/sections/0/title"]

        assert Enum.map(as_admin["findings"], & &1["path"]) ==
                 ["/sections/0/title", "/sections/0/note", "/secret"]

        assert as_writer["details"] == as_admin["details"]
      end
    end

    test "leaves out a cross-field rule that names a field the caller may not read", ctx do
      ctx = %{ctx | type: "pubfind_cross_#{ctx.n}"}

      any_of = fn names ->
        %{"any" => Enum.map(names, &%{"field" => &1, "operator" => "non_empty"})}
      end

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => ctx.type,
            "title" => "Cross",
            "visibility" => "public",
            "fields" => [
              %{"name" => "title", "type" => "string"},
              %{"name" => "isbn", "type" => "string"},
              %{"name" => "gtin", "type" => "string"},
              %{"name" => "stock_no", "type" => "string", "private" => true}
            ],
            "cross_validations" => [
              %{
                "name" => "open",
                "title" => "One product number is needed",
                "level" => "error",
                "fields" => ["isbn", "gtin"],
                "rule" => any_of.(["isbn", "gtin"])
              },
              %{
                "name" => "part_hidden",
                "title" => "One stock number is needed",
                "level" => "error",
                "fields" => ["isbn", "stock_no"],
                "rule" => any_of.(["isbn", "stock_no"])
              }
            ]
          },
          ctx.dataset,
          ctx.scope
        )

      enforce(ctx, true)

      for {as_writer, as_admin} <-
            Enum.zip(direct(ctx, ctx.writer, %{}), direct(ctx, ctx.admin, %{})) do
        assert [%{"params" => %{"name" => "open"}}] = as_writer["findings"]
        refute Jason.encode!(as_writer["findings"]) =~ "stock_no"
        assert Enum.map(as_admin["findings"], & &1["params"]["name"]) == ["open", "part_hidden"]
        assert as_writer["details"] == as_admin["details"]
      end
    end

    test "judges a cross-field rule on a list's fields when the list is empty or missing", ctx do
      ctx = %{ctx | type: "pubfind_rows_#{ctx.n}"}

      rule = fn name, field ->
        predicates = Enum.map(["open", field], &%{"field" => &1, "operator" => "non_empty"})

        %{
          "name" => name,
          "level" => "error",
          "fields" => ["open", field],
          "rule" => %{"any" => predicates}
        }
      end

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => ctx.type,
            "title" => "Rows",
            "visibility" => "public",
            "fields" => [
              %{"name" => "title", "type" => "string"},
              %{"name" => "open", "type" => "string"},
              %{
                "name" => "rows",
                "type" => "arrayOf",
                "of" => %{
                  "type" => "composite",
                  "fields" => [
                    %{"name" => "side", "type" => "string"},
                    %{"name" => "note", "type" => "string", "private" => true}
                  ]
                }
              }
            ],
            "cross_validations" => [rule.("shown", "rows.side"), rule.("hidden", "rows.note")]
          },
          ctx.dataset,
          ctx.scope
        )

      enforce(ctx, true)

      for content <- [%{}, %{"rows" => []}],
          {as_writer, as_admin} <-
            Enum.zip(direct(ctx, ctx.writer, content), direct(ctx, ctx.admin, content)) do
        assert Enum.map(as_writer["findings"], & &1["params"]["name"]) == ["shown"]
        assert Enum.map(as_admin["findings"], & &1["params"]["name"]) == ["shown", "hidden"]
        assert as_writer["details"] == as_admin["details"]
      end
    end

    test "keeps the readable item types of a list that also has an encrypted one", ctx do
      ctx = %{ctx | type: "pubfind_union_#{ctx.n}"}

      member = fn name, field ->
        required = %{"name" => field, "type" => "string", "validation" => %{"required" => true}}
        %{"name" => name, "type" => "composite", "fields" => [required]}
      end

      sealed_seo = %{
        "name" => "code",
        "type" => "string",
        "encrypted" => true,
        "validation" => %{"required" => true}
      }

      schema!(ctx, ctx.type, [
        %{"name" => "title", "type" => "string"},
        %{
          "name" => "rows",
          "type" => "arrayOf",
          "of" => [member.("open", "side"), Map.put(member.("shut", "pin"), "encrypted", true)]
        },
        Map.update!(member.("seo", "line"), "fields", &(&1 ++ [sealed_seo]))
      ])

      content = %{
        "rows" => [%{"_type" => "open", "_key" => "a"}, %{"_type" => "shut", "_key" => "b"}],
        "seo" => %{"other" => "x"}
      }

      enforce(ctx, true)

      for {as_writer, as_admin} <-
            Enum.zip(direct(ctx, ctx.writer, content), direct(ctx, ctx.admin, content)) do
        assert Enum.map(as_writer["findings"], & &1["path"]) == ["/rows/0/side", "/seo/line"]

        assert Enum.map(as_admin["findings"], & &1["path"]) ==
                 ["/rows/0/side", "/rows/1/pin", "/seo/line", "/seo/code"]

        assert as_writer["details"] == as_admin["details"]
      end
    end

    test "lists an item of an unknown type or shape beside an encrypted item type", ctx do
      ctx = %{ctx | type: "pubfind_typo_#{ctx.n}"}

      member = fn name, field ->
        %{
          "name" => name,
          "type" => "composite",
          "fields" => [%{"name" => field, "type" => "string"}]
        }
      end

      schema!(ctx, ctx.type, [
        %{"name" => "title", "type" => "string"},
        %{
          "name" => "rows",
          "type" => "arrayOf",
          "of" => [member.("open", "side"), Map.put(member.("shut", "pin"), "encrypted", true)]
        }
      ])

      content = %{"rows" => [%{"_type" => "typo", "_key" => "a"}, "not an object"]}
      enforce(ctx, true)

      for as_writer <- direct(ctx, ctx.writer, content) do
        assert Enum.map(as_writer["findings"], &{&1["path"], &1["code"]}) ==
                 [{"/rows/0", "unknown_type"}, {"/rows/1", "expected_object"}]
      end
    end

    test "lists a cross-field rule on a part of a list's items that no field declares", ctx do
      ctx = %{ctx | type: "pubfind_refs_#{ctx.n}"}
      names = ["open", "authors._ref"]

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => ctx.type,
            "title" => "Refs",
            "visibility" => "public",
            "fields" => [
              %{"name" => "title", "type" => "string"},
              %{"name" => "open", "type" => "string"},
              %{"name" => "authors", "type" => "arrayOf", "of" => %{"type" => "reference"}}
            ],
            "cross_validations" => [
              %{
                "name" => "credited",
                "level" => "error",
                "fields" => names,
                "rule" => %{
                  "any" => Enum.map(names, &%{"field" => &1, "operator" => "non_empty"})
                }
              }
            ]
          },
          ctx.dataset,
          ctx.scope
        )

      enforce(ctx, true)

      for content <- [%{}, %{"authors" => []}], as_writer <- direct(ctx, ctx.writer, content) do
        assert Enum.map(as_writer["findings"], & &1["params"]["name"]) == ["credited"]
      end
    end

    test "lists an owner's own fields for the owner", ctx do
      ctx = %{ctx | type: "pubfind_owned_#{ctx.n}"}

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => ctx.type,
            "title" => "Owned",
            "visibility" => "public",
            "owner_scoped" => true,
            "fields" => [
              %{"name" => "title", "type" => "string"},
              %{
                "name" => "mine",
                "type" => "string",
                "visibility" => "owner_only",
                "validation" => %{"max" => 5}
              }
            ]
          },
          ctx.dataset,
          ctx.scope
        )

      user = Barkpark.AccountsFixtures.register_user("pubfind-owner-#{ctx.n}@example.com")
      {:ok, _} = Tenancy.Auth.create_membership(ctx.ws.id, user.id, "member", "user")
      owner = "pubfind-owner-#{ctx.n}"

      {:ok, _} =
        Auth.create_token(owner, "owner", ctx.dataset, ~w(read write publish), ctx.ws.id,
          owner_user_id: user.id
        )

      enforce(ctx, true)
      content = %{"mine" => "too long for five"}

      for {as_owner, as_writer} <-
            Enum.zip(direct(ctx, owner, content), direct(ctx, ctx.writer, content)) do
        assert Enum.map(as_owner["findings"], & &1["path"]) == ["/mine"]
        assert as_writer["findings"] == []
        assert as_owner["details"] == as_writer["details"]
      end
    end
  end

  test "an encrypted field without a value is left out for a caller who may not read it", ctx do
    ctx = %{ctx | type: "pubfind_sealed_#{ctx.n}"}
    required = %{"required" => true}

    schema!(ctx, ctx.type, [
      %{"name" => "title", "type" => "string"},
      %{"name" => "sealed", "type" => "string", "encrypted" => true, "validation" => required},
      %{"name" => "summary", "type" => "string", "validation" => required}
    ])

    draft!(ctx, "sealed", %{}, ctx.writer)

    as_writer = refused(publish(ctx, "sealed", ctx.writer))
    assert Enum.map(as_writer["findings"], & &1["path"]) == ["/summary"]

    as_admin = refused(publish(ctx, "sealed"))
    assert Enum.map(as_admin["findings"], & &1["path"]) == ["/sealed", "/summary"]
    assert as_writer["details"] == as_admin["details"]
  end

  test "a nested address finding's message is its text in details", ctx do
    ctx = %{ctx | type: "pubfind_links_#{ctx.n}"}

    schema!(ctx, ctx.type, [
      %{"name" => "title", "type" => "string"},
      %{
        "name" => "links",
        "type" => "arrayOf",
        "of" => %{"type" => "composite", "fields" => [%{"name" => "url", "type" => "url"}]}
      }
    ])

    draft!(ctx, "links", %{"links" => [%{"_key" => "a", "url" => "#top"}]})
    error = refused(publish(ctx, "links"))

    assert error["details"] == %{"links" => ["/links/0/url: Not a valid URL"]}

    assert error["findings"] == [
             %{
               "path" => "/links/0/url",
               "message" => "/links/0/url: Not a valid URL",
               "code" => "url_invalid",
               "params" => %{}
             }
           ]
  end

  describe "the other doors that publish" do
    setup ctx do
      base = "/w/#{ctx.ws.slug}/p/#{ctx.proj.slug}/v2025-02-19/data"
      {:ok, base: base}
    end

    test "a direct publish (createOrReplace with publish: true)", ctx do
      row = %{"createOrReplace" => doc(ctx, "direct", several()), "publish" => true}
      assert refused(mutate(ctx, ctx.admin, [row]))["findings"] == @several_findings
      refute stored(ctx, "direct")
    end

    test "Sanity's data/mutate: a create of the published id", ctx do
      body = %{"mutations" => [%{"create" => doc(ctx, "alias", several())}]}
      resp = post_json(ctx.admin, "#{ctx.base}/mutate/#{ctx.dataset}", body)
      assert refused(resp)["findings"] == @several_findings
      refute stored(ctx, "alias")
    end

    test "Sanity's data/actions: a publish of a stored draft", ctx do
      draft!(ctx, "action", several())
      op = PublishReviewTestHelpers.approve_token(ctx.admin, ctx.dataset, "action", ctx.type)

      action = %{
        "actionType" => "sanity.action.document.publish",
        "publishedId" => "action",
        "publishApproval" => op["publishApproval"]
      }

      resp = post_json(ctx.admin, "#{ctx.base}/actions/#{ctx.dataset}", %{"actions" => [action]})
      assert refused(resp)["findings"] == @several_findings
      refute stored(ctx, "action")
    end
  end

  test "the address and number checks only a publish makes are findings too", ctx do
    ctx = %{ctx | type: "pubfind_flat_#{ctx.n}"}

    schema!(ctx, ctx.type, [
      %{"name" => "title", "type" => "string"},
      %{"name" => "website", "type" => "url"},
      %{"name" => "count", "type" => "number"},
      %{"name" => "summary", "type" => "string", "validation" => %{"required" => true}}
    ])

    draft!(ctx, "flat", %{"website" => "#top", "count" => "abc"})
    error = refused(publish(ctx, "flat"))

    assert error["findings"] == [
             %{
               "path" => "/summary",
               "message" => "Required",
               "code" => "required",
               "params" => %{}
             },
             %{
               "path" => "/count",
               "message" => "Must be a number",
               "code" => "not_a_number",
               "params" => %{"expected" => "number"}
             },
             %{
               "path" => "/website",
               "message" => "Not a valid URL",
               "code" => "url_invalid",
               "params" => %{}
             }
           ]

    assert error["details"] == %{
             "summary" => ["Required"],
             "count" => ["Must be a number"],
             "website" => ["Not a valid URL"]
           }
  end
end

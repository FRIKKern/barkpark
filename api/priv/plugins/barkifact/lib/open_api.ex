defmodule Barkpark.Plugins.Barkifact.OpenApi do
  @moduledoc false

  alias Barkpark.Plugins.Barkifact

  @string %{"type" => "string"}
  @nullable_string %{"type" => ["string", "null"]}
  @nonempty %{"type" => "string", "minLength" => 1}
  @size %{"type" => "integer", "minimum" => 0}
  @text_size Map.put(@size, "maximum", 16 * 1_048_576)
  @binary_size Map.put(@size, "maximum", 15 * 1_048_576)
  @publish_files 255
  @datetime %{"type" => "string", "format" => "date-time"}
  @json "application/json"

  def spec do
    %{
      operations: %{
        "barkifact.read-revision" =>
          operation("200", %{"oneOf" => [ref("TextFile"), ref("BinaryFile")]}, errors: ["503"])
          |> put_in(
            ["responses", "404", "description"],
            "Document, revision or file unavailable."
          ),
        "barkifact.publish" =>
          operation("201", ref("Receipt"), errors: ~w(400 402 409 413 422 503))
          |> put_in(["responses", "200"], response("Published a new revision.", ref("Receipt")))
          |> Map.put("requestBody", body("PublishInput")),
        "barkifact.list" =>
          operation("200", ref("List"),
            errors: ["422"],
            parameters: [
              query(
                "limit",
                %{"type" => "integer", "minimum" => 1, "maximum" => 100, "default" => 50},
                "Page size."
              ),
              query("cursor", @string, "Continue from the previous nextCursor.")
            ]
          ),
        "barkifact.read" =>
          operation("200", %{"oneOf" => [ref("Detail"), ref("TextFile"), ref("BinaryFile")]},
            errors: ["503"],
            parameters: [
              query(
                "path",
                @nonempty,
                "Return one file at this relative path. UTF-8 text without null bytes comes back as text, other bytes as base64."
              )
            ]
          ),
        "barkifact.update" =>
          operation("200", ref("Receipt"), errors: ~w(400 409 413 422 503))
          |> Map.put("requestBody", body("UpdateInput")),
        "barkifact.delete" => operation("202", ref("DeleteConfirmation")),
        "barkifact.rollback" =>
          operation("200", ref("Receipt"), errors: ~w(400 409 413 422 503))
          |> Map.put("requestBody", body("RollbackInput")),
        "barkifact.versions" => operation("200", ref("Versions")),
        "barkifact.files" =>
          operation("200", untrusted_object(%{"files" => array(ref("FileMetadata"))}))
      },
      schemas: Map.new(schemas(), fn {name, schema} -> {"Barkifact" <> name, schema} end)
    }
  end

  defp schemas do
    file = %{"path" => @nonempty, "contentType" => @nonempty, "size" => @size}

    receipt = %{
      "id" => @nonempty,
      "rev" => @nonempty,
      "title" => @nonempty,
      "description" => @nullable_string,
      "icon" => @nullable_string,
      "visibility" => %{"type" => "string", "enum" => ~w(private workspace)},
      "files" => array(ref("FileMetadata")),
      "createdAt" => @datetime,
      "updatedAt" => @datetime
    }

    metadata = %{
      "capabilities" => %{"anyOf" => [ref("Capabilities"), %{"type" => "null"}]},
      "contract" => %{"type" => ["object", "null"]},
      "typeRef" => @nullable_string
    }

    input =
      receipt
      |> Map.take(~w(title description icon visibility))
      |> Map.merge(metadata)
      |> Map.put("capabilities", %{"anyOf" => [ref("CapabilitiesInput"), %{"type" => "null"}]})
      |> Map.put("contract", %{"anyOf" => [ref("ContractInput"), %{"type" => "null"}]})
      |> Map.put("title", @string)
      |> Map.put("replaceFiles", %{
        "type" => "boolean",
        "description" => "true keeps only the files sent; the default keeps omitted files."
      })
      |> Map.put(
        "entry",
        Map.put(
          @nonempty,
          "description",
          "The HTML served as index.html, up to 16 MB. Larger than 64 KB, it is stored as a media asset."
        )
      )

    %{
      "FileMetadata" => object(file),
      "TextFile" => untrusted_object(Map.put(file, "text", @string)),
      "BinaryFile" => untrusted_object(Map.put(file, "base64", @string)),
      "TextFileInput" =>
        object(Map.merge(file, %{"text" => @string, "size" => @text_size}))
        |> Map.put(
          "description",
          "UTF-8 text. Up to 64 KB is stored inline, larger text as a media asset."
        ),
      "BinaryFileInput" =>
        object(Map.merge(file, %{"base64" => @string, "size" => @binary_size}))
        |> Map.put(
          "description",
          "Standard padded base64. size is the decoded byte length. Stored as a media asset."
        ),
      "Detail" =>
        receipt
        |> Map.merge(metadata)
        |> Map.put("entry", @nonempty)
        |> Map.put(
          "files",
          array(
            file
            |> Map.put("text", @string)
            |> object(~w(contentType path size))
            |> Map.put(
              "description",
              "text is present for inline text. Read other files by path."
            )
          )
        )
        |> untrusted_object(),
      "Receipt" => untrusted_object(receipt),
      "ReceiptMetadata" => object(receipt),
      "List" =>
        untrusted_object(%{
          "barkifacts" => array(ref("ReceiptMetadata")),
          "nextCursor" => @nullable_string
        }),
      "DeleteConfirmation" =>
        untrusted_object(%{
          "id" => @nonempty,
          "deleted" => %{"const" => false},
          "needsHuman" => %{"const" => true},
          "confirmUrl" => %{"type" => "string", "format" => "uri"}
        }),
      "RollbackInput" => object(%{"ifRev" => @nonempty, "toRev" => @nonempty}),
      "Versions" => untrusted_object(%{"versions" => array(version())}),
      "Capabilities" => read_capabilities_schema(),
      "CapabilitiesInput" => portable_capabilities_schema(),
      "ContractInput" => portable_contract_schema(),
      "PublishInput" =>
        input
        |> Map.merge(%{"id" => @nonempty, "ifRev" => @nonempty, "files" => file_changes(file)})
        |> object([])
        |> Map.put("if", %{"required" => ["id"]})
        |> Map.put("then", %{"required" => ["ifRev"]})
        |> Map.put("else", %{
          "required" => ["entry"],
          "not" => %{"required" => ["ifRev"]},
          "properties" => %{"files" => array(file_input()) |> Map.put("maxItems", @publish_files)}
        })
        |> Map.put(
          "description",
          "title overrides the HTML title; if omitted, the first nonblank <title> in the first 8192 bytes is used."
        ),
      "UpdateInput" =>
        input
        |> Map.put("ifRev", @nonempty)
        |> Map.put("files", file_changes(file))
        |> object(["ifRev"]),
      "Conflict" => untrusted_object(Map.put(receipt, "error", error_details("rev_mismatch")))
    }
  end

  defp file_input, do: %{"oneOf" => [ref("TextFileInput"), ref("BinaryFileInput")]}

  defp file_changes(file) do
    null = %{"type" => "null"}

    upserts =
      for {key, size} <- [{"text", @text_size}, {"base64", @binary_size}] do
        file
        |> Map.merge(%{key => @string, "size" => size})
        |> object(["contentType", "size", key])
      end

    %{
      "oneOf" => [
        array(%{
          "oneOf" => [
            ref("TextFileInput"),
            ref("BinaryFileInput"),
            object(%{"path" => @nonempty, "text" => null})
          ]
        })
        |> Map.put("maxItems", @publish_files),
        %{
          "type" => "object",
          "maxProperties" => @publish_files,
          "additionalProperties" => %{"oneOf" => upserts ++ [null]}
        }
      ]
    }
  end

  defp version do
    object(%{
      "rev" => @nonempty,
      "inserted_at" => @datetime,
      "actor" =>
        object(%{
          "kind" => @nullable_string,
          "id" => @nullable_string,
          "label" => @nullable_string
        }),
      "action" => %{"const" => "publish"},
      "title" => @nonempty
    })
  end

  defp read_capabilities_schema do
    names = array(@string)

    %{
      "oneOf" => [
        names,
        %{
          "type" => "object",
          "properties" => %{
            "capabilities" => names,
            "db" => %{"type" => "object", "properties" => %{"read" => names, "write" => names}}
          }
        }
      ]
    }
  end

  defp portable_contract_schema do
    # Translate the installed version pattern's anchors to ECMA-262.
    update_in(Barkifact.contract_schema(), ["properties", "version", "pattern"], fn pattern ->
      pattern |> String.replace_prefix("\\A", "^") |> String.replace_suffix("\\z", "(?![\\s\\S])")
    end)
  end

  defp portable_capabilities_schema do
    # Express the installed schema's Unicode whitespace pattern in ECMA-262.
    pattern =
      "[^\\u0009-\\u000D\\u0020\\u0085\\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000]"

    Enum.reduce(~w(read write), Barkifact.capabilities_schema(), fn operation, schema ->
      put_in(
        schema,
        ["oneOf", Access.at(1), "properties", "db", "properties", operation, "items", "pattern"],
        pattern
      )
    end)
  end

  defp operation(status, schema, opts \\ []) do
    errors = ~w(401 403 404 429) ++ Keyword.get(opts, :errors, [])

    dataset =
      query(
        "dataset",
        %{"type" => "string", "pattern" => "^[a-z0-9][a-z0-9_-]*$", "maxLength" => 63},
        "Dataset slug. Defaults to production or the dataset bound to the token."
      )

    %{
      "parameters" => [dataset | Keyword.get(opts, :parameters, [])],
      "responses" =>
        Map.new([{status, response("Success.", schema)} | Enum.map(errors, &error_response/1)])
    }
  end

  @shared_errors %{"401" => "Unauthorized", "403" => "Forbidden", "429" => "RateLimited"}

  defp error_response(status) when is_map_key(@shared_errors, status),
    do: {status, %{"$ref" => "#/components/responses/#{@shared_errors[status]}"}}

  defp error_response("400"),
    do: {"400", response("Malformed JSON request body.", error("malformed"))}

  defp error_response("404"),
    do: {"404", response("Workspace, dataset, document or file unavailable.", error("not_found"))}

  defp error_response("409"),
    do:
      {"409",
       response(
         "The revision precondition failed. The body includes the live receipt.",
         ref("Conflict")
       )}

  defp error_response("422") do
    schema = %{
      "anyOf" => [
        untrusted_object(%{
          "error" => error_details(~w(invalid_input too_many_files version_too_many_files))
        }),
        shared_error()
      ]
    }

    {"422",
     response(
       "Invalid request body or pagination parameters, more than 255 files in one request, or more than 511 files in one version.",
       schema
     )}
  end

  defp error_response("402"),
    do: {"402", response("Workspace document quota reached.", shared_error())}

  defp error_response("413") do
    schema = %{
      "anyOf" => [
        untrusted_object(%{"error" => error_details(~w(file_too_large version_too_large))}),
        shared_error()
      ]
    }

    {"413",
     response(
       "A text file over 16 MB, a binary file over 15 MB, a version over 256 MB, or a document or request body that is too large.",
       schema
     )}
  end

  defp error_response("503") do
    schema = %{"anyOf" => [error("storage_unavailable"), shared_error()]}
    {"503", response("Document or file storage is temporarily unavailable.", schema)}
  end

  defp error(code), do: object(%{"error" => error_details(code)})

  defp error_details(codes) when is_list(codes),
    do: object(%{"code" => %{"enum" => codes}, "message" => @string})

  defp error_details(code), do: object(%{"code" => %{"const" => code}, "message" => @string})
  defp shared_error, do: %{"$ref" => "#/components/schemas/Error"}

  defp query(name, schema, description),
    do: %{
      "in" => "query",
      "name" => name,
      "required" => false,
      "schema" => schema,
      "description" => description
    }

  defp ref(name), do: %{"$ref" => "#/components/schemas/Barkifact#{name}"}
  defp array(items), do: %{"type" => "array", "items" => items}

  defp untrusted_object(properties),
    do: object(Map.merge(properties, %{"untrusted" => %{"const" => true}, "notice" => @string}))

  defp object(properties), do: object(properties, properties |> Map.keys() |> Enum.sort())

  defp object(properties, required),
    do: %{"type" => "object", "properties" => properties, "required" => required}

  defp content(schema), do: %{@json => %{"schema" => schema}}
  defp body(name), do: %{"required" => true, "content" => content(ref(name))}

  defp response(description, schema),
    do: %{"description" => description, "content" => content(schema)}
end

defmodule Barkpark.CastErrorStatusContractTest do
  @moduledoc """
  THE GROUND TRUTH for the "CastError" folklore, pinned by a run rather than
  quoted from a comment.

  For years comments across this tree said "a non-UUID id would raise
  `Ecto.CastError` → 500". BOTH halves are wrong:

    * **The module.** Binding a non-castable binary to a `:binary_id` column
      raises `%Ecto.Query.CastError{}`. `Ecto.CastError` is a DIFFERENT struct
      (it comes from `Ecto.Type.cast!` / changeset casting, e.g. a mixed
      atom/string-keyed map) and fires ZERO times on the query path. An
      `assert_raise Ecto.CastError` written from the old wording can never
      match — it would look like a guard test and pin nothing.

    * **The status.** `phoenix_ecto` carries a `Plug.Exception` impl for BOTH
      structs mapping them to **400** (`phoenix_ecto/lib/phoenix_ecto/plug.ex`
      — `{Ecto.CastError, 400}, {Ecto.Query.CastError, 400}`). 500 is Plug's
      `Any` fallback (`plug/lib/plug/exceptions.ex`), which on these paths
      covers the nil / non-binary `FunctionClauseError` class instead.

  An unguarded by-id fetch therefore answers an OPAQUE 400 `internal_error`,
  not a 500, and never the clean 404 the caller wanted. That is still a defect
  — it is just not the defect the folklore described, and a builder who writes
  a test from the folklore writes a vacuous one.
  """
  use Barkpark.DataCase, async: true

  import Ecto.Query

  alias Barkpark.Repo
  alias Barkpark.Tenancy.Workspace

  @garbage "not-a-uuid"

  describe "the HTTP status phoenix_ecto maps it to" do
    test "Ecto.Query.CastError is 400, NOT 500" do
      err =
        assert_raise Ecto.Query.CastError, fn ->
          Repo.one(from(w in Workspace, where: w.id == ^@garbage, select: w.id))
        end

      assert Plug.Exception.status(err) == 400
      refute Plug.Exception.status(err) == 500
    end
  end
end

# Run from the pinned api/ checkout, in a new VM for each phase.
alias Barkpark.{Media, Release, Repo}

phase = System.fetch_env!("C109_PHASE")
receipt = System.fetch_env!("C109_RECEIPT")
if phase == "setup", do: Release.migrate()
Release.seed_boot!()

case phase do
  "setup" ->
    rows =
      for name <- ~w(target refused protected) do
        path = Path.join(System.fetch_env!("C109_ROOT"), name <> ".bin")
        upload = %Plug.Upload{path: path, filename: Path.basename(path)}
        {:ok, file} = Media.upload(upload, "production")
        %{} = Barkpark.Plugins.Media.Assets.find_by_media_file_id(file.id, "production")
        sql = "SELECT to_jsonb(m) FROM media_files m WHERE id=$1::text::uuid"
        [[raw]] = Repo.query!(sql, [file.id]).rows
        %{name: name, rawRow: raw}
      end

    File.write!(receipt, Jason.encode!(rows), [:exclusive])

  phase when phase in ~w(writer commit fence resume fence-resume effect-failure) ->
    test =
      if phase in ~w(commit resume),
        do: "media_pending_delete_live.exs",
        else: "local_write_live.exs"

    %{"phase" => ^phase} =
      System.fetch_env!("C105_PROOF_INPUT") |> File.read!() |> Jason.decode!()

    ExUnit.start(autorun: false)
    Code.require_file(Path.join("test/barkpark/media", test))
    %{total: 1, failures: 0, skipped: 0, excluded: 0} = result = ExUnit.run()

    # Compare both sides of the restart, including the captured asset documents.
    if phase in ~w(fence resume) do
      sql = "SELECT to_jsonb(o) FROM media_delete_operations_v1 o"
      [[%{"state" => "pending_cleanup"} = operation]] = Repo.query!(sql).rows
      snapshot = Path.join(System.fetch_env!("C109_ROOT"), "pending.json")

      case phase do
        "fence" -> File.write!(snapshot, Jason.encode!(operation), [:exclusive])
        "resume" -> ^operation = snapshot |> File.read!() |> Jason.decode!()
      end
    end

    File.write!(receipt, Jason.encode!(result), [:exclusive])
end

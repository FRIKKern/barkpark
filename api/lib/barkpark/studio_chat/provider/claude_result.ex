defmodule Barkpark.StudioChat.Provider.ClaudeResult do
  @moduledoc """
  What a frame of Claude Code says about how its turn ended.

  Captured on 2.1.207, 2.1.211 and 2.1.352: a turn whose call failed ends with
  `subtype: "success"`, `is_error: true` and `terminal_reason: "api_error"`,
  whatever went wrong. So neither the subtype nor `api_error` says what it was.
  The `assistant` frame before it names it in `error` (`authentication_failed`,
  `model_not_found`, `billing_error`, `rate_limit`, `server_error`), and the
  result carries the HTTP status in `api_error_status`, or none when no call was
  answered. The captures: `test/fixtures/claude_chat/unauthed_stream.ndjson` and
  `model_not_found_stream.ndjson`.
  """

  @doc """
  True when Claude Code had no login, or one that was refused. A result without a
  status is one only when its text asks for a login ("Not logged in · Please run
  /login"): a lost connection carries no status either.
  """
  @spec auth_failure?(term()) :: boolean()
  def auth_failure?(%{"type" => "assistant"} = ev) do
    ev["error"] == "authentication_failed" or
      get_in(ev, ["message", "error"]) == "authentication_failed"
  end

  def auth_failure?(%{"type" => "result", "is_error" => true} = ev) do
    case ev["api_error_status"] do
      nil -> is_binary(ev["result"]) and String.contains?(ev["result"], "/login")
      status -> status in [401, 403]
    end
  end

  def auth_failure?(_), do: false

  @doc """
  True when the turn failed because the model does not exist, or the login may
  not use it. Claude Code reads every 404 that way.
  """
  @spec model_not_found?(term()) :: boolean()
  def model_not_found?(%{"type" => "result", "is_error" => true, "api_error_status" => 404}),
    do: true

  def model_not_found?(_), do: false

  @doc "True for a real success: the subtype says so and the error facts agree."
  @spec result_success?(term()) :: boolean()
  def result_success?(%{"type" => "result"} = ev),
    do: ev["subtype"] == "success" and ev["is_error"] != true

  def result_success?(_), do: false
end

defmodule BarkparkWeb.StudioPage do
  @moduledoc """
  For tests that use Studio in Chrome one act at a time: the test says what the
  person does, the page answers with what it shows, and the test reads the store
  in between.

  The script is a file beside this one that calls `drive` of `studio_page.mjs`
  with its acts. An act that cannot be done, or a state that does not come,
  ends the test red with the act's name.
  """
  import BarkparkWeb.ConnCase
  import ExUnit.Assertions
  import ExUnit.Callbacks, only: [start_supervised!: 1]
  import Phoenix.ConnTest
  import Plug.Conn

  alias Barkpark.{Auth, Tenancy}

  @endpoint BarkparkWeb.Endpoint
  @dataset "production"

  @doc "Starts a server and Chrome, signed in to the default workspace."
  def start(script, permissions \\ ~w(read write)) do
    raw = "studio-page-" <> Ecto.UUID.generate()
    workspace_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "studio page", @dataset, permissions, workspace_id)
    server = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
    assert {:ok, {_, port}} = ThousandIsland.listener_info(server)

    signed_in = post(scoped_conn(), "/login", %{"token" => raw})
    assert redirected_to(signed_in, 302)

    browser =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [Path.join(__DIR__, script)]
      ])

    tell(browser, %{
      origin: "http://localhost:#{port}",
      cookies: fetch_cookies(recycle_scoped(signed_in)).req_cookies
    })

    browser
  end

  @doc "One act of the person's. Gives back what the page then shows."
  def act(browser, name, details \\ %{}) do
    tell(browser, Map.put(details, :act, name))
    said = heard(browser, "")
    refute said["failed"], "#{name}: #{said["failed"]}"
    said
  end

  @doc "Closes the browser when nothing in it reads any more."
  def leave(browser) do
    BarkparkWeb.QuietPages.wait()
    tell(browser, %{act: "leave"})
    assert_receive {^browser, {:exit_status, 0}}, 20_000
  end

  @doc "Waits, some 10 seconds at most, for `holds?` to be true. Gives back whether it is."
  def comes?(holds?, tries \\ 100) do
    cond do
      holds?.() ->
        true

      tries == 0 ->
        false

      true ->
        Process.sleep(100)
        comes?(holds?, tries - 1)
    end
  end

  defp tell(browser, line), do: Port.command(browser, Jason.encode!(line) <> "\n")

  # The answer is one line of JSON. Any other line is node's own, and is kept
  # for the message if the answer does not come.
  defp heard(browser, output) do
    receive do
      {^browser, {:data, data}} ->
        output = output <> data
        whole = output |> String.split("\n") |> Enum.drop(-1)

        case for(line <- whole, {:ok, %{} = said} <- [Jason.decode(line)], do: said) do
          [said | _] -> said
          [] -> heard(browser, output)
        end

      {^browser, {:exit_status, status}} ->
        flunk("The browser script ended (#{status}): #{output}")
    after
      60_000 -> flunk("The browser script went quiet: #{output}")
    end
  end
end

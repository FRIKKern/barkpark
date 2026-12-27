defmodule BarkparkWeb.Studio.ComponentReadMemo do
  @moduledoc """
  A Studio LiveComponent's event starts with an empty request memo (#33671).

  `StudioLive` empties `Barkpark.Content.WriteScope.request_memo/4` at the top
  of every parent callback, so one callback never reads what the one before it
  memoized. A `phx-target`ed event runs the COMPONENT's lifecycle instead and
  never passes those parent hooks, so without this a component's write event
  read whatever the last parent callback had memoized.

  Every Studio LiveComponent that handles events calls `attach/1` from its
  `mount/1`. In a page of a former version its events stop there
  (`OldPage.attach_component/1`). Outside a memoizing process the reset is a cheap no-op.
  """

  alias Barkpark.Content.WriteScope

  @doc "Attach the reset to a LiveComponent socket's `:handle_event` stage."
  def attach(%Phoenix.LiveView.Socket{} = socket) do
    socket
    |> BarkparkWeb.Studio.OldPage.attach_component()
    |> Phoenix.LiveView.attach_hook(:read_memo_reset_event, :handle_event, &reset/3)
  end

  defp reset(_event, _params, socket) do
    WriteScope.reset_request_memo()
    {:cont, socket}
  end
end

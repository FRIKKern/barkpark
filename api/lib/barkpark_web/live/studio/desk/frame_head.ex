defmodule BarkparkWeb.Studio.Desk.FrameHead do
  @moduledoc """
  The controls a document pane's header shows before its editor lands, as a
  `<template>` the page draws once (task-32a5956065c81200).

  At a click on a document row, `bp-desk.js` draws a frame for the document
  pane at once; the server's pane on hold for the editor replaces it a frame
  later, and the editor after the load. The held pane's header has the focus
  button and the close "×" (`PaneComponent`); a frame drawn without them
  showed the two buttons popping in. The frame copies this template's
  controls, made inert (`bp-desk.js` `skeleton()`), so the frame and the held
  pane look the same until the editor lands. Drawn by the server, the copy
  carries the same icon, classes and size as the real ones.
  """
  use Phoenix.Component

  @doc """
  The template, by the id `bp-desk.js` reads. Its controls look as
  `FocusMode.button/1` (off) and the pane's close link do, and are neither:
  no id, label or event, so nothing reads them as a second button.
  """
  def template(assigns) do
    ~H"""
    <template id="desk-frame-head">
      <button type="button" class="dk-split dk-focus icon-btn">
        <BarkparkWeb.Icons.icon name="maximize-2" size={14} />
      </button>
      <a class="dk-close icon-btn"><span aria-hidden="true">×</span></a>
    </template>
    """
  end
end

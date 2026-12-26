defmodule BarkparkWeb.StudioLocale do
  @moduledoc """
  The one seam between a workspace's `settings["locale"]` and the gettext
  locale the Studio chrome renders in (Gyldendal parity E7).

  Sanity's agency Studio runs `@sanity/locale-nb-no`; the twin's Barkpark
  Studio spoke English on every button, card and fallback. The workspace
  carries its locale as BCP-47 (`nb-NO`, the spelling Sanity's packages use);
  gettext wants the directory spelling (`nb_NO`). Nothing else in the tree
  should know both spellings.

  `put/1` is process-local (Gettext keeps the locale in the process
  dictionary), so the Studio calls it on every `handle_params` — the same
  place the workspace is resolved, and the place a mid-session scope switch
  re-runs — and the login page calls it from the request process. Schema
  titles/descriptions are never translated here: they are already the
  content owner's words.
  """

  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Tenancy

  @doc "BCP-47 (`nb-NO`) → gettext directory (`nb_NO`)."
  @spec gettext_locale(String.t()) :: String.t()
  def gettext_locale(locale) when is_binary(locale), do: String.replace(locale, "-", "_")
  def gettext_locale(_), do: gettext_locale(Tenancy.default_locale())

  @doc "The workspace's Studio locale in gettext spelling; `en` for nil/unknown."
  @spec resolve(Tenancy.Workspace.t() | nil) :: String.t()
  def resolve(workspace), do: gettext_locale(Tenancy.workspace_locale(workspace))

  @doc """
  The page language for `<html lang>`: the locale this process renders in, in
  BCP-47 spelling (`nb-NO`, `en`). The Studio puts the workspace locale before
  the layout renders, so a Norwegian Studio is no longer declared English to
  screen readers (task-c227351a938bcf9c); a surface that puts none stays `en`.
  """
  @spec html_lang() :: String.t()
  def html_lang do
    BarkparkWeb.Gettext |> Gettext.get_locale() |> String.replace("_", "-")
  end

  @doc """
  PortableDoc render opts in the locale this process renders in, so the
  renderer's own words (form Yes/No, task status, empty states) match the
  Studio or reader around them (task-8e96278fc4ee7097). A process that put no
  locale renders `en`, byte-identical to a render without `:locale`.
  """
  @spec pd_opts(map()) :: map()
  def pd_opts(opts \\ %{}) when is_map(opts),
    do: Map.put(opts, :locale, Gettext.get_locale(BarkparkWeb.Gettext))

  @doc "Put the workspace's locale on the current process for the render that follows."
  @spec put(Tenancy.Workspace.t() | nil) :: String.t()
  def put(workspace) do
    locale = resolve(workspace)
    Gettext.put_locale(BarkparkWeb.Gettext, locale)

    # The renderer's words follow this workspace too; hand it the locale we
    # already loaded so its render opts cost no second workspace query.
    with %Tenancy.Workspace{id: id} <- workspace,
         do:
           Barkpark.Content.Labels.remember_workspace_locale(
             id,
             Tenancy.workspace_locale(workspace)
           )

    locale
  end

  @doc """
  Put the locale of the workspace that OWNS a public document (the paper
  reader, the public sheet): its language is the page's language, so a screen
  reader speaks the text in the voice it was written in. Takes the workspace
  when the caller already loaded it, else looks it up by id; an unknown or
  missing workspace reads as the default locale.
  """
  @spec put_owner(Tenancy.Workspace.t() | term(), String.t() | nil) :: String.t()
  def put_owner(%Tenancy.Workspace{} = workspace, _workspace_id), do: put(workspace)
  def put_owner(_workspace, workspace_id), do: put(Tenancy.get_workspace_by_id(workspace_id))

  @doc "Put a locale by its BCP-47 name (used by the login page's return_to resolution)."
  @spec put_named(String.t() | nil) :: String.t()
  def put_named(locale) do
    locale = if locale in Tenancy.known_locales(), do: locale, else: Tenancy.default_locale()
    Gettext.put_locale(BarkparkWeb.Gettext, gettext_locale(locale))
    gettext_locale(locale)
  end

  @doc """
  The strings a web component renders itself (bp-media-picker, bp-reference-
  picker), in the CURRENT process locale, as the JSON the server stamps on the
  element as `data-strings`. The component keeps its English literal for every
  key that is absent, so an element without the attribute is byte-identical to
  today.
  """
  @spec component_strings(:media | :reference) :: String.t()
  def component_strings(:media) do
    Jason.encode!(%{
      "upload" => gettext("Upload file"),
      "browse" => gettext("Browse library"),
      "upload_button" => gettext("Upload"),
      # The desk's image bar (chrome="bar"); "Select" here is the action, not
      # the field type the bare msgid names.
      "drag_paste" => gettext("Drag or paste image here"),
      "select" => pgettext("image action", "Select"),
      "bar_label" => gettext("Drop, paste or upload an image"),
      "replace_label" => gettext("Drop or paste an image to replace it"),
      "preview_alt" => gettext("Preview of uploaded image"),
      "options_menu" => gettext("Open image options menu"),
      # The desk's "Edit hotspot and crop" dialog (bp-desk-image.js); %{…}
      # slots are filled client-side.
      "crop_open" => gettext("Open image edit dialog"),
      "crop_title" => gettext("Edit hotspot and crop"),
      "crop_close" => gettext("Close dialog"),
      "crop_label" => gettext("Hotspot & Crop"),
      "crop_help" =>
        gettext(
          "Adjust the rectangle to crop image. Adjust the circle to specify the area that should always be visible."
        ),
      "crop_tool" => gettext("%{title}: hotspot and crop", title: "%{title}"),
      "crop_hotspot" => gettext("Hotspot: arrow keys move it"),
      "crop_hotspot_value" =>
        gettext("centre %{x} across, %{y} down; %{width} wide, %{height} high",
          x: "%{x}",
          y: "%{y}",
          width: "%{width}",
          height: "%{height}"
        ),
      "crop_crop" => gettext("Crop: arrow keys move it"),
      "crop_crop_value" =>
        gettext("left %{left}, top %{top}, right %{right}, bottom %{bottom}",
          left: "%{left}",
          top: "%{top}",
          right: "%{right}",
          bottom: "%{bottom}"
        ),
      "crop_size" => gettext("Cropped image size: %{size} pixels", size: "%{size}"),
      "crop_square" => pgettext("crop preview", "Square"),
      "crop_panorama" => pgettext("crop preview", "Panorama"),
      "download" => gettext("Download"),
      "copy_url" => gettext("Copy URL"),
      "remove_short" => gettext("Remove"),
      "alt" => gettext("Alt text"),
      "alt_placeholder" => gettext("Describe the image for people who cannot see it"),
      "remove" => gettext("Remove image"),
      "empty" => gettext("No image selected — drop a file, or click to upload"),
      "replace" => gettext("Replace image"),
      "add" => gettext("Add image"),
      "add_short" => gettext("+ Add image"),
      "add_an_image" => gettext("Add an image"),
      "add_featured" => gettext("Add a featured image"),
      "drop_hint" => gettext("Drop a file, click to upload, or browse the library"),
      "focal" => gettext("Click the image to set its focal point"),
      "asset" => gettext("Asset"),
      "broken" => gettext("Image unavailable — drop a file, or click to replace"),
      "uploading" => gettext("Uploading…"),
      "options" => gettext("Right-click for image options"),
      "not_added" => gettext("The image was not added"),
      "not_added_why" =>
        gettext(
          "Its field was removed or changed first. The image is in the library: choose it again where you want it."
        ),
      "library" => gettext("Media library"),
      "search" => gettext("Search assets…"),
      "close" => gettext("Close"),
      "image_options" => gettext("Image options"),
      "search_assets" => gettext("Search assets"),
      "search_assets_placeholder" => gettext("Search assets…"),
      "no_matching_assets" => gettext("No matching assets"),
      "loading" => gettext("Loading…"),
      "library_error" => gettext("Could not load media library.")
    })
  end

  # The media library's words (bp-asset-explorer), keyed by their English: the
  # component looks each text up and falls back to the key. %{name} slots are
  # handed through verbatim and filled client-side, like :reference's
  # %{types}. Lowercase keys are the codes it shows as words: asset kinds,
  # processing states and visibility.
  def component_strings(:asset_explorer) do
    Jason.encode!(%{
      # The status facet's values (task-9b39b33f9b4e63c2); the processing and
      # visibility values below were already here, keyed by the raw value.
      "draft" => gettext("draft"),
      "published" => gettext("published"),
      "%{count} assets" => gettext("%{count} assets", count: "%{count}"),
      "%{count} assets match" => gettext("%{count} assets match", count: "%{count}"),
      "%{count} searches" => gettext("%{count} searches", count: "%{count}"),
      "%{loaded} in %{name}" =>
        gettext("%{loaded} in %{name}", loaded: "%{loaded}", name: "%{name}"),
      "%{what} copied" => gettext("%{what} copied", what: "%{what}"),
      "1 asset" => gettext("1 asset"),
      "1 asset matches" => gettext("1 asset matches"),
      "Add selected to folder" => gettext("Add selected to folder"),
      "Add to collection" => gettext("Add to collection"),
      "Add to collection…" => gettext("Add to collection…"),
      "Added to collection" => gettext("Added to collection"),
      "All" => gettext("All"),
      "All assets" => gettext("All assets"),
      "Asset checked out" => gettext("Asset checked out"),
      "Audio" => gettext("Audio"),
      "audio" => gettext("audio"),
      "Best match" => gettext("Best match"),
      "Cancel" => gettext("Cancel"),
      "Check out" => gettext("Check out"),
      "Checked out" => gettext("Checked out"),
      "Checked out by %{who}" => gettext("Checked out by %{who}", who: "%{who}"),
      # The fixed holder words Media.Storage.Actor.display/2 sends.
      "you" => gettext("you"),
      "another editor" => gettext("another editor"),
      "Checkout failed" => gettext("Checkout failed"),
      "Checkout released" => gettext("Checkout released"),
      "Clear all" => gettext("Clear all"),
      "Collection created" => gettext("Collection created"),
      "Collection name" => gettext("Collection name"),
      "Collection: %{value}" => gettext("Collection: %{value}", value: "%{value}"),
      "Collections" => gettext("Collections"),
      "Copy" => gettext("Copy"),
      "Copy link" => gettext("Copy link"),
      "Could not add to collection" => gettext("Could not add to collection"),
      "Could not create collection" => gettext("Could not create collection"),
      "Couldn't load your media library — the request failed." =>
        gettext("Couldn't load your media library — the request failed."),
      "Create folder" => gettext("Create folder"),
      "document" => gettext("document"),
      "Document" => gettext("Document"),
      "Documents" => gettext("Documents"),
      "Edit metadata" => gettext("Edit metadata"),
      "Enter a collection name" => gettext("Enter a collection name"),
      "failed" => gettext("failed"),
      "Filtered search" => gettext("Filtered search"),
      "Find assets…  (/ to focus)" => gettext("Find assets…  (/ to focus)"),
      "Folder" => gettext("Folder"),
      "Folder collections hold curated sets of assets." =>
        gettext("Folder collections hold curated sets of assets."),
      "Format" => gettext("Format"),
      "Generate link" => gettext("Generate link"),
      "Grid" => gettext("Grid"),
      "Grid view" => gettext("Grid view"),
      "image" => gettext("image"),
      "Images" => gettext("Images"),
      "Kind" => gettext("Kind"),
      "Kind: %{value}" => gettext("Kind: %{value}", value: "%{value}"),
      "Library" => gettext("Library"),
      "Link" => gettext("Link"),
      "List" => gettext("List"),
      "List view" => gettext("List view"),
      "Load more" => gettext("Load more"),
      "Load more · %{count} remaining" =>
        gettext("Load more · %{count} remaining", count: "%{count}"),
      "Loading assets…" => gettext("Loading assets…"),
      "Locked" => gettext("Locked"),
      "Name" => gettext("Name"),
      "New folder" => gettext("New folder"),
      "Newest first" => gettext("Newest first"),
      "No assets match" => gettext("No assets match"),
      "No assets match these filters — try removing one or search for something broader." =>
        gettext(
          "No assets match these filters — try removing one or search for something broader."
        ),
      "No assets yet — upload a file to get started." =>
        gettext("No assets yet — upload a file to get started."),
      "No folders yet — click + to create one." =>
        gettext("No folders yet — click + to create one."),
      "No matches before" => gettext("No matches before"),
      "Oldest first" => gettext("Oldest first"),
      "Open file" => gettext("Open file"),
      "Original" => gettext("Original"),
      "Other" => gettext("Other"),
      "other" => gettext("other"),
      "Popular" => gettext("Popular"),
      "Preview" => gettext("Preview"),
      "private" => gettext("private"),
      "Processing" => gettext("Processing"),
      "processing" => gettext("processing"),
      "public" => gettext("public"),
      "Public share link" => gettext("Public share link"),
      "ready" => gettext("ready"),
      "Recent" => gettext("Recent"),
      "Recently updated" => gettext("Recently updated"),
      "Refine" => gettext("Refine"),
      "Relations" => gettext("Relations"),
      "Release" => gettext("Release"),
      "Release failed" => gettext("Release failed"),
      "Remove failed" => gettext("Remove failed"),
      "Remove from collection" => gettext("Remove from collection"),
      "Removed from collection" => gettext("Removed from collection"),
      "Result view" => gettext("Result view"),
      "Retry" => gettext("Retry"),
      "Revoke" => gettext("Revoke"),
      "Revoke failed" => gettext("Revoke failed"),
      "Rotate link" => gettext("Rotate link"),
      "Search assets" => gettext("Search assets"),
      "Search: %{value}" => gettext("Search: %{value}", value: "%{value}"),
      "Select an asset or collection" => gettext("Select an asset or collection"),
      "Asset details" => gettext("Asset details"),
      "Share link" => gettext("Share link"),
      "Share link created" => gettext("Share link created"),
      "Share link failed" => gettext("Share link failed"),
      "Share link revoked" => gettext("Share link revoked"),
      "Showing %{loaded} of %{total} assets" =>
        gettext("Showing %{loaded} of %{total} assets", loaded: "%{loaded}", total: "%{total}"),
      "Showing %{loaded} of %{total} in %{name}" =>
        gettext("Showing %{loaded} of %{total} in %{name}",
          loaded: "%{loaded}",
          name: "%{name}",
          total: "%{total}"
        ),
      "Size" => gettext("Size"),
      "Smart collection" => gettext("Smart collection"),
      "Sort results" => gettext("Sort results"),
      "Status" => gettext("Status"),
      "Tags" => gettext("Tags"),
      "This folder is empty — upload files or add assets from All assets." =>
        gettext("This folder is empty — upload files or add assets from All assets."),
      "Thumb" => gettext("Thumb"),
      "Thumbnail" => gettext("Thumbnail"),
      "Updated" => gettext("Updated"),
      "Upload" => gettext("Upload"),
      "Upload blocked — your session has ended. Sign in again." =>
        gettext("Upload blocked — your session has ended. Sign in again."),
      "Upload complete" => gettext("Upload complete"),
      "Upload failed (%{status})" => gettext("Upload failed (%{status})", status: "%{status}"),
      "Upload failed — check that the API is running" =>
        gettext("Upload failed — check that the API is running"),
      "Use Refine or clear filters to broaden" =>
        gettext("Use Refine or clear filters to broaden"),
      "Video" => gettext("Video"),
      "video" => gettext("video"),
      "Video preview" => gettext("Video preview"),
      "Visibility" => gettext("Visibility"),
      # The inspector's "Used in" list (bp-asset-explorer-usage.js).
      "Used in" => gettext("Used in"),
      "Not used anywhere" => gettext("Not used anywhere"),
      "Checking where this file is used…" => gettext("Checking where this file is used…"),
      "Could not check where this file is used" =>
        gettext("Could not check where this file is used"),
      "Showing the first %{shown} of %{total}." =>
        gettext("Showing the first %{shown} of %{total}.", shown: "%{shown}", total: "%{total}"),
      "Published" => gettext("Published"),
      "Draft" => gettext("Draft"),
      # The bulk bar, delete steps and drop zone (bp-asset-explorer-bulk.js).
      "%{count} files deleted" => gettext("%{count} files deleted", count: "%{count}"),
      "%{count} files were not deleted" =>
        gettext("%{count} files were not deleted", count: "%{count}"),
      "%{count} selected" => gettext("%{count} selected", count: "%{count}"),
      "%{failed} of %{count} could not be added" =>
        gettext("%{failed} of %{count} could not be added",
          count: "%{count}",
          failed: "%{failed}"
        ),
      "%{failed} of %{count} could not be removed" =>
        gettext("%{failed} of %{count} could not be removed",
          count: "%{count}",
          failed: "%{failed}"
        ),
      "1 file deleted" => gettext("1 file deleted"),
      "1 file was not deleted" => gettext("1 file was not deleted"),
      "Add to folder" => gettext("Add to folder"),
      "Add to folder…" => gettext("Add to folder…"),
      "Added %{count} to %{name}" =>
        gettext("Added %{count} to %{name}", count: "%{count}", name: "%{name}"),
      "Clear selection" => gettext("Clear selection"),
      "Close" => gettext("Close"),
      "Could not be deleted" => gettext("Could not be deleted"),
      "Delete" => gettext("Delete"),
      "Delete %{count} files that documents use?" =>
        gettext("Delete %{count} files that documents use?", count: "%{count}"),
      "Delete %{count} files?" => gettext("Delete %{count} files?", count: "%{count}"),
      "Delete 1 file that documents use?" => gettext("Delete 1 file that documents use?"),
      "Delete 1 file?" => gettext("Delete 1 file?"),
      "Delete anyway" => gettext("Delete anyway"),
      "Delete failed (%{status})" => gettext("Delete failed (%{status})", status: "%{status}"),
      "Deleting… %{done} of %{total}" =>
        gettext("Deleting… %{done} of %{total}", done: "%{done}", total: "%{total}"),
      "Documents that use these files will show a broken file. This cannot be undone." =>
        gettext("Documents that use these files will show a broken file. This cannot be undone."),
      "Drop files to upload" => gettext("Drop files to upload"),
      "Remove from folder" => gettext("Remove from folder"),
      "Removed %{count} from %{name}" =>
        gettext("Removed %{count} from %{name}", count: "%{count}", name: "%{name}"),
      "Select %{name}" => gettext("Select %{name}", name: "%{name}"),
      "Selected files" => gettext("Selected files"),
      "The delete request failed. The list shows what is left." =>
        gettext("The delete request failed. The list shows what is left."),
      "This cannot be undone. Files that documents use are kept." =>
        gettext("This cannot be undone. Files that documents use are kept."),
      "Used by %{count} documents" => gettext("Used by %{count} documents", count: "%{count}"),
      "Used by 1 document" => gettext("Used by 1 document"),
      "Working… %{done} of %{total}" =>
        gettext("Working… %{done} of %{total}", done: "%{done}", total: "%{total}"),
      "You do not have permission to change these files." =>
        gettext("You do not have permission to change these files."),
      "Your session has ended. Sign in again." =>
        gettext("Your session has ended. Sign in again.")
    })
  end

  # The paper editor hooks' words (bp-paper-editor-hooks.js, task-e8a5c972b7720591):
  # the save status, the save-conflict and related-Paper banners, history and
  # field-validity messages and the block menu. Keyed by the English text the
  # hooks fall back to; %{slots} are left for the hooks to fill.
  def component_strings(:paper_hooks) do
    Jason.encode!(%{
      "Auto-saved" => gettext("Auto-saved"),
      "Block actions" => gettext("Block actions"),
      # The export menu (bp-paper-export.js, task-a5ba0a62b64635ac).
      "%{block}: not included in Markdown export" =>
        gettext("%{block}: not included in Markdown export", block: "%{block}"),
      "Copied" => gettext("Copied"),
      "Copy as Markdown" => gettext("Copy as Markdown"),
      "Download Markdown" => gettext("Download Markdown"),
      "Export" => gettext("Export"),
      "Markdown is text first. A block it cannot hold becomes a one-line note." =>
        gettext("Markdown is text first. A block it cannot hold becomes a one-line note."),
      "Print / Save as PDF" => gettext("Print / Save as PDF"),
      "Print opens the published page in a new tab." =>
        gettext("Print opens the published page in a new tab."),
      "Print uses the published version. Changes in this draft are not in it." =>
        gettext("Print uses the published version. Changes in this draft are not in it."),
      "Publish this paper to print it." => gettext("Publish this paper to print it."),
      "The browser did not allow the copy. Download the file instead." =>
        gettext("The browser did not allow the copy. Download the file instead."),
      "The paper is still loading. Try again in a moment." =>
        gettext("The paper is still loading. Try again in a moment."),
      # The find bar (bp-paper-find-bar.js, task-c1bf7f10239f73bf).
      "%{index} of %{count}" =>
        gettext("%{index} of %{count}", index: "%{index}", count: "%{count}"),
      "%{count} more in step and tab titles, which find does not search" =>
        gettext("%{count} more in step and tab titles, which find does not search",
          count: "%{count}"
        ),
      "Close" => gettext("Close"),
      "Find" => gettext("Find"),
      "Find and replace" => gettext("Find and replace"),
      "Match case" => gettext("Match case"),
      "Next match" => gettext("Next match"),
      "No matches" => gettext("No matches"),
      "Previous match" => gettext("Previous match"),
      "Replace" => gettext("Replace"),
      "Replace all" => gettext("Replace all"),
      "Replace with" => gettext("Replace with"),
      "Replaced %{count}" => gettext("Replaced %{count}", count: "%{count}"),
      "Show replace" => gettext("Show replace"),
      "Copy or download this exact old-reference draft, then use Discard old draft. It will not be applied to the replacement." =>
        gettext(
          "Copy or download this exact old-reference draft, then use Discard old draft. It will not be applied to the replacement."
        ),
      "Could not save this block as a master." =>
        gettext("Could not save this block as a master."),
      "Delete block" => gettext("Delete block"),
      "description" => gettext("description"),
      "Discard old draft" => gettext("Discard old draft"),
      "Download old field draft" => gettext("Download old field draft"),
      "Download or copy this exact draft before explicitly discarding it." =>
        gettext("Download or copy this exact draft before explicitly discarding it."),
      "Enter a number greater than zero, or leave blank for automatic." =>
        gettext("Enter a number greater than zero, or leave blank for automatic."),
      "Enter a number." => gettext("Enter a number."),
      "Enter a positive whole number." => gettext("Enter a positive whole number."),
      "Enter a whole number." => gettext("Enter a whole number."),
      "Enter a whole number from 1 to 6." => gettext("Enter a whole number from 1 to 6."),
      "Keep mine" => gettext("Keep mine"),
      "master" => gettext("master"),
      "Maximum must be at least the minimum." => gettext("Maximum must be at least the minimum."),
      "Move down" => gettext("Move down"),
      "Move up" => gettext("Move up"),
      "Nothing to show yet." => gettext("Nothing to show yet."),
      "Part of the document template" => gettext("Part of the document template"),
      "Redo was not confirmed. Try again." => gettext("Redo was not confirmed. Try again."),
      "Redoing…" => gettext("Redoing…"),
      "Related Paper changed" => gettext("Related Paper changed"),
      "Retained %{field} draft" => gettext("Retained %{field} draft", field: "%{field}"),
      "Review" => gettext("Review"),
      "Review retained draft" => gettext("Review retained draft"),
      "Save paused" => gettext("Save paused"),
      "Save paused after one hour of retries. Unsaved work remains here; copy it before reloading." =>
        gettext(
          "Save paused after one hour of retries. Unsaved work remains here; copy it before reloading."
        ),
      "Save paused — retry required." => gettext("Save paused — retry required."),
      "Save paused — review required." => gettext("Save paused — review required."),
      "Save paused: this browser cannot create a safe retry ID. Your edits are still here." =>
        gettext(
          "Save paused: this browser cannot create a safe retry ID. Your edits are still here."
        ),
      "Save paused: this nested editor lost its document position. Your edits are still here; copy them before reloading." =>
        gettext(
          "Save paused: this nested editor lost its document position. Your edits are still here; copy them before reloading."
        ),
      "Saved as master: %{title}" => gettext("Saved as master: %{title}", title: "%{title}"),
      "Saving…" => gettext("Saving…"),
      "Server revision %{revision}. Keep mine retries your edits on that revision; Use latest discards them." =>
        gettext(
          "Server revision %{revision}. Keep mine retries your edits on that revision; Use latest discards them.",
          revision: "%{revision}"
        ),
      "Server revision %{revision}. No exact retry payload is available. Use latest explicitly discards this retained draft." =>
        gettext(
          "Server revision %{revision}. No exact retry payload is available. Use latest explicitly discards this retained draft.",
          revision: "%{revision}"
        ),
      "Server revision %{revision}. Row positions may have changed. Keep mine is unavailable for positional collections; Use latest explicitly discards this draft." =>
        gettext(
          "Server revision %{revision}. Row positions may have changed. Keep mine is unavailable for positional collections; Use latest explicitly discards this draft.",
          revision: "%{revision}"
        ),
      "Step must be greater than zero." => gettext("Step must be greater than zero."),
      "Technical details" => gettext("Technical details"),
      "Text" => gettext("Text"),
      "This change is more than one hour old and can no longer be restored." =>
        gettext("This change is more than one hour old and can no longer be restored."),
      "This change no longer matches the current document." =>
        gettext("This change no longer matches the current document."),
      "This document changed elsewhere. Your edits are still here." =>
        gettext("This document changed elsewhere. Your edits are still here."),
      "This draft has a pending or attempted save for the old reference. Copy or download it; retry and discard are unavailable here." =>
        gettext(
          "This draft has a pending or attempted save for the old reference. Copy or download it; retry and discard are unavailable here."
        ),
      "This history step could not be validated." =>
        gettext("This history step could not be validated."),
      "This history step is no longer available for this document." =>
        gettext("This history step is no longer available for this document."),
      "This history step is unavailable." => gettext("This history step is unavailable."),
      "This history step was already used. Make a new edit to continue." =>
        gettext("This history step was already used. Make a new edit to continue."),
      "This related Paper was replaced before your %{field} draft was sent." =>
        gettext("This related Paper was replaced before your %{field} draft was sent.",
          field: "%{field}"
        ),
      "This related Paper was replaced before your %{field} draft was sent. The draft was not applied to the replacement." =>
        gettext(
          "This related Paper was replaced before your %{field} draft was sent. The draft was not applied to the replacement.",
          field: "%{field}"
        ),
      "This related Paper was replaced while your %{field} save was unresolved." =>
        gettext("This related Paper was replaced while your %{field} save was unresolved.",
          field: "%{field}"
        ),
      "This related Paper was replaced while your %{field} save was unresolved. Download the retained draft while its result is confirmed." =>
        gettext(
          "This related Paper was replaced while your %{field} save was unresolved. Download the retained draft while its result is confirmed.",
          field: "%{field}"
        ),
      "This retained draft has no safe exact rebase path." =>
        gettext("This retained draft has no safe exact rebase path."),
      "This save has an unresolved server outcome and cannot be discarded here." =>
        gettext("This save has an unresolved server outcome and cannot be discarded here."),
      "This save may already have reached the server. It cannot be discarded safely here." =>
        gettext(
          "This save may already have reached the server. It cannot be discarded safely here."
        ),
      "title" => gettext("title"),
      "Unbind property" => gettext("Unbind property"),
      "Undo was not confirmed. Try again." => gettext("Undo was not confirmed. Try again."),
      "Undoing…" => gettext("Undoing…"),
      "unknown" => gettext("unknown"),
      "Unsaved changes — fix invalid fields." => gettext("Unsaved changes — fix invalid fields."),
      "Unsaved draft payload" => gettext("Unsaved draft payload"),
      "Use latest" => gettext("Use latest"),
      "Use latest discards edits to %{ids} through this click." =>
        gettext("Use latest discards edits to %{ids} through this click.", ids: "%{ids}"),
      "Value must be at least %{min}." =>
        gettext("Value must be at least %{min}.", min: "%{min}"),
      "Value must be at most %{max}." => gettext("Value must be at most %{max}.", max: "%{max}"),
      "✓ Auto-saved" => gettext("✓ Auto-saved")
    })
  end

  # The paper canvas (api/assets/paper-editor) reads this map, keyed by the
  # ENGLISH text, through its one `t()` helper (src/i18n.js), stamped on each
  # canvas run's host (task-addade22d350314a). `%{name}` slots are filled
  # client-side, so they pass through verbatim here.
  def component_strings(:paper_canvas) do
    # The canvas paints the reader's own markup (a callout's tone summary, a
    # form's Yes/No), so it carries the renderer's words too, under the same
    # English keys (task-8e96278fc4ee7097). The canvas's own words win a clash.
    Barkpark.PortableDoc.Render.Chrome.strings()
    |> Map.merge(%{
      "+ footer" => gettext("+ footer"),
      "2-track grid · 2 cards" => gettext("2-track grid · 2 cards"),
      "7 blocks · kicker → TOC" => gettext("7 blocks · kicker → TOC"),
      "a quoted passage" => gettext("a quoted passage"),
      "Action" => gettext("Action"),
      "Edit empty ingress" => gettext("Edit empty ingress"),
      "Edit empty paragraph" => gettext("Edit empty paragraph"),
      "Select hidden divider" => gettext("Select hidden divider"),
      "action href" => gettext("action href"),
      "action label" => gettext("action label"),
      "Action label" => gettext("Action label"),
      "%{label} (first of %{count} hidden blocks)" =>
        gettext("%{label} (first of %{count} hidden blocks)",
          label: "%{label}",
          count: "%{count}"
        ),
      "Add a block below" => gettext("Add a block below"),
      "Add a block below (click)" => gettext("Add a block below (click)"),
      "Add a kicker…" => gettext("Add a kicker…"),
      "Add an image" => gettext("Add an image"),
      "Add names, separated by · …" => gettext("Add names, separated by · …"),
      "Add option" => gettext("Add option"),
      "Align centre" => gettext("Align centre"),
      "Align left" => gettext("Align left"),
      "Align right" => gettext("Align right"),
      "Annotated figure" => gettext("Annotated figure"),
      "Array of" => gettext("Array of"),
      "Article chrome" => gettext("Article chrome"),
      "author / credit line" => gettext("author / credit line"),
      "Basic fields" => gettext("Basic fields"),
      "Block" => gettext("Block"),
      "Block options" => gettext("Block options"),
      "Bold" => gettext("Bold"),
      "Boolean" => gettext("Boolean"),
      "Bullet list" => gettext("Bullet list"),
      "Bulleted list" => gettext("Bulleted list"),
      "bulleted or ordered" => gettext("bulleted or ordered"),
      "Button" => gettext("Button"),
      "Button label" => gettext("Button label"),
      "Byline" => gettext("Byline"),
      "call-to-action button" => gettext("call-to-action button"),
      "Callout" => gettext("Callout"),
      "Callout title" => gettext("Callout title"),
      # What a paste had to leave out (task-76c5440175affe20).
      "Pasted the text. Left out: %{what}. Add it separately: drag the image file in, or insert the block from the menu." =>
        gettext(
          "Pasted the text. Left out: %{what}. Add it separately: drag the image file in, or insert the block from the menu.",
          what: "%{what}"
        ),
      "an image" => gettext("an image"),
      "a video" => gettext("a video"),
      "an embed" => gettext("an embed"),
      "a diagram" => gettext("a diagram"),
      "a %{type} block" => gettext("a %{type} block", type: "%{type}"),
      "API call" => gettext("API call"),
      "Chart" => gettext("Chart"),
      "Chat message" => gettext("Chat message"),
      "Code change" => gettext("Code change"),
      "Field" => gettext("Field"),
      "Form" => gettext("Form"),
      "Links to papers" => gettext("Links to papers"),
      "Map" => gettext("Map"),
      "Numbers" => gettext("Numbers"),
      "Shared" => gettext("Shared"),
      "Task" => gettext("Task"),
      "Timeline" => gettext("Timeline"),
      "an unknown block" => gettext("an unknown block"),
      "something in the text" => gettext("something in the text"),
      "the name on a quote" => gettext("the name on a quote"),
      "%{what} (×%{count})" => gettext("%{what} (×%{count})", what: "%{what}", count: "%{count}"),
      "caption" => gettext("caption"),
      "Can't redo this: it has been changed elsewhere since." =>
        gettext("Can't redo this: it has been changed elsewhere since."),
      "Can't undo this: it has been changed elsewhere since." =>
        gettext("Can't undo this: it has been changed elsewhere since."),
      # A turn-into key, row or typed mark that is refused.
      "Can't change this: something in it would be lost, such as its title, name or picture." =>
        gettext(
          "Can't change this: something in it would be lost, such as its title, name or picture."
        ),
      "Can't change this: that kind of block can't be used here." =>
        gettext("Can't change this: that kind of block can't be used here."),
      "Can't change this: the document template doesn't allow it." =>
        gettext("Can't change this: the document template doesn't allow it."),
      "Caption" => gettext("Caption"),
      "captioned block" => gettext("captioned block"),
      "Card" => gettext("Card"),
      "Card action label" => gettext("Card action label"),
      "Card title" => gettext("Card title"),
      "Change image" => gettext("Change image"),
      "chart · regions, refline, callout" => gettext("chart · regions, refline, callout"),
      "Checklist" => gettext("Checklist"),
      "Clear formatting" => gettext("Clear formatting"),
      "Click, or press Enter, to choose from the media library" =>
        gettext("Click, or press Enter, to choose from the media library"),
      "Code" => gettext("Code"),
      "code language" => gettext("code language"),
      "Code list" => gettext("Code list"),
      "collapsible details" => gettext("collapsible details"),
      "Color" => gettext("Color"),
      "Columns" => gettext("Columns"),
      "Command palette filter" => gettext("Command palette filter"),
      "Composite" => gettext("Composite"),
      "Configure table" => gettext("Configure table"),
      "console frame" => gettext("console frame"),
      "Contents" => gettext("Contents"),
      "contents — no entries yet" => gettext("contents — no entries yet"),
      "Date & time" => gettext("Date & time"),
      "Delete" => gettext("Delete"),
      "Diagram" => gettext("Diagram"),
      "diagram caption" => gettext("diagram caption"),
      "Diagram caption" => gettext("Diagram caption"),
      "dismiss" => gettext("dismiss"),
      "Display (own line)" => gettext("Display (own line)"),
      "Divider" => gettext("Divider"),
      "Drag to move · click for options" => gettext("Drag to move · click for options"),
      "Drag to resize the column" => gettext("Drag to resize the column"),
      "Duplicate" => gettext("Duplicate"),
      "E = mc^2" => gettext("E = mc^2"),
      "Edit" => gettext("Edit"),
      "Edit annotation" => gettext("Edit annotation"),
      "Edit action label" => gettext("Edit action label"),
      "Edit diagram" => gettext("Edit diagram"),
      "Edit number" => gettext("Edit number"),
      "Edit object" => gettext("Edit object"),
      "Edit options" => gettext("Edit options"),
      "embed a spreadsheet" => gettext("embed a spreadsheet"),
      "Emoji" => gettext("Emoji"),
      "Entries (indent two spaces per level; `text | anchor`)" =>
        gettext("Entries (indent two spaces per level; `text | anchor`)"),
      "Equation" => gettext("Equation"),
      "equation — no tex source" => gettext("equation — no tex source"),
      "EXPECTED" => gettext("EXPECTED"),
      "expected" => gettext("expected"),
      "Eyebrow" => gettext("Eyebrow"),
      "Field label" => gettext("Field label"),
      "Figure" => gettext("Figure"),
      "figure caption" => gettext("figure caption"),
      "File" => gettext("File"),
      "filter (e.g. proj:x)" => gettext("filter (e.g. proj:x)"),
      "footer" => gettext("footer"),
      "Footnotes" => gettext("Footnotes"),
      "footnotes — none yet" => gettext("footnotes — none yet"),
      "Format" => gettext("Format"),
      "Format %{mark}" => gettext("Format %{mark}", mark: "%{mark}"),
      "grid" => gettext("grid"),
      "Grid of cards" => gettext("Grid of cards"),
      "h1 — section title" => gettext("h1 — section title"),
      "Heading" => gettext("Heading"),
      "Heading %{level}" => gettext("Heading %{level}", level: "%{level}"),
      "Heading 1" => gettext("Heading 1"),
      "Heading 2" => gettext("Heading 2"),
      "Heading 3" => gettext("Heading 3"),
      "Heading 4" => gettext("Heading 4"),
      "Heading 5" => gettext("Heading 5"),
      "Heading 6" => gettext("Heading 6"),
      "hex swatch value" => gettext("hex swatch value"),
      "Highlight" => gettext("Highlight"),
      "highlighted quote" => gettext("highlighted quote"),
      "horizontal rule" => gettext("horizontal rule"),
      "Image" => gettext("Image"),
      "Internal Link" => gettext("Internal Link"),
      "Image field" => gettext("Image field"),
      "Ingress" => gettext("Ingress"),
      "Inline code" => gettext("Inline code"),
      "insert" => gettext("insert"),
      "Insert" => gettext("Insert"),
      # Declared inline objects (canvas/inline-object.js, task-85fee859cf3bfef6).
      "Inline" => gettext("Inline"),
      "inside the paragraph" => gettext("inside the paragraph"),
      "Edit %{name}" => gettext("Edit %{name}", name: "%{name}"),
      "Save" => gettext("Save"),
      "Cancel" => gettext("Cancel"),
      "Required" => gettext("Required"),
      "required" => gettext("required"),
      "Insert %{block}" => gettext("Insert %{block}", block: "%{block}"),
      "Insert block" => gettext("Insert block"),
      "Introduction | intro\n  Background" => gettext("Introduction | intro\n  Background"),
      "insert link" => gettext("insert link"),
      "Italic" => gettext("Italic"),
      "kicker over the title" => gettext("kicker over the title"),
      "label" => gettext("label"),
      "labelled annotation" => gettext("labelled annotation"),
      "labelled panels" => gettext("labelled panels"),
      "lang" => gettext("lang"),
      "Language" => gettext("Language"),
      "language" => gettext("language"),
      "lead paragraph" => gettext("lead paragraph"),
      "Legend" => gettext("Legend"),
      "legend" => gettext("legend"),
      "level 2 heading" => gettext("level 2 heading"),
      "level 3 heading" => gettext("level 3 heading"),
      "level 4 heading" => gettext("level 4 heading"),
      "level 5 heading" => gettext("level 5 heading"),
      "level 6 heading" => gettext("level 6 heading"),
      "Link" => gettext("Link"),
      "link another document" => gettext("link another document"),
      "Link preview" => gettext("Link preview"),
      "Link to page" => gettext("Link to page"),
      "Link URL" => gettext("Link URL"),
      "List" => gettext("List"),
      "live" => gettext("live"),
      "Live dashboard section" => gettext("Live dashboard section"),
      "Localized text" => gettext("Localized text"),
      "Long text" => gettext("Long text"),
      "Loop" => gettext("Loop"),
      "Markdown source" => gettext("Markdown source"),
      "Markdown source is unavailable inside a Figure because it could create extra blocks." =>
        gettext(
          "Markdown source is unavailable inside a Figure because it could create extra blocks."
        ),
      "Masters" => gettext("Masters"),
      "Masthead" => gettext("Masthead"),
      "Maximum" => gettext("Maximum"),
      "Media & reference" => gettext("Media & reference"),
      "Mermaid diagram" => gettext("Mermaid diagram"),
      "Mermaid source" => gettext("Mermaid source"),
      "Minimum" => gettext("Minimum"),
      "monospace block" => gettext("monospace block"),
      # Modifier key names in a slash or palette row's chord (Ctrl+Shift+8) off a Mac.
      "Ctrl" => pgettext("keyboard key", "Ctrl"),
      "Alt" => pgettext("keyboard key", "Alt"),
      "Shift" => pgettext("keyboard key", "Shift"),
      "Move down" => gettext("Move down"),
      "Move up" => gettext("Move up"),
      "multi-column layout" => gettext("multi-column layout"),
      "multi-language string" => gettext("multi-language string"),
      "multi-line value" => gettext("multi-line value"),
      "navigate" => gettext("navigate"),
      "Nested too deep to show" => gettext("Nested too deep to show"),
      "No blocks match" => gettext("No blocks match"),
      "No commands match" => gettext("No commands match"),
      "No equation yet — type TeX below" => gettext("No equation yet — type TeX below"),
      "No image yet — paste or drop a picture, or enter a URL below" =>
        gettext("No image yet — paste or drop a picture, or enter a URL below"),
      "No matching pages" => gettext("No matching pages"),
      "No video yet — paste a video url below" =>
        gettext("No video yet — paste a video url below"),
      "Not saved: block %{number} is shown as JSON, and source mode does not edit it." =>
        gettext(
          "Not saved: block %{number} is shown as JSON, and source mode does not edit it.",
          number: "%{number}"
        ),
      "Not saved: block %{number} is shown as JSON. Delete it and save first, then make your other changes." =>
        gettext(
          "Not saved: block %{number} is shown as JSON. Delete it and save first, then make your other changes.",
          number: "%{number}"
        ),
      "Not saved: source mode could not read this change. Your text is kept." =>
        gettext("Not saved: source mode could not read this change. Your text is kept."),
      "Note" => gettext("Note"),
      "Notes, one per line" => gettext("Notes, one per line"),
      "Numbered" => gettext("Numbered"),
      "Numbered list" => gettext("Numbered list"),
      "numbered notes" => gettext("numbered notes"),
      "numbered steps with bodies" => gettext("numbered steps with bodies"),
      "object of subfields" => gettext("object of subfields"),
      "One footnote per line" => gettext("One footnote per line"),
      "Open" => gettext("Open"),
      "Open menu" => gettext("Open menu"),
      "Option %{n} label" => gettext("Option %{n} label", n: "%{n}"),
      "Option %{n} value" => gettext("Option %{n} value", n: "%{n}"),
      "Ordered list" => gettext("Ordered list"),
      "outline of entries" => gettext("outline of entries"),
      "page title size" => gettext("page title size"),
      "Paragraph" => gettext("Paragraph"),
      "Number" => gettext("Number"),
      "numeric value" => gettext("numeric value"),
      "Paper text" => gettext("Paper text"),
      "Part of the document template" => gettext("Part of the document template"),
      "Paste link, ↵ to apply" => gettext("Paste link, ↵ to apply"),
      "path/to/file" => gettext("path/to/file"),
      "pick one option" => gettext("pick one option"),
      "picture from a url" => gettext("picture from a url"),
      "pipeline stage node" => gettext("pipeline stage node"),
      "plain body text" => gettext("plain body text"),
      "Poster url" => gettext("Poster url"),
      "poster url (optional)" => gettext("poster url (optional)"),
      "Presets" => gettext("Presets"),
      "Primary" => gettext("Primary"),
      "Pullquote" => gettext("Pullquote"),
      "Quote" => gettext("Quote"),
      "Read only: Markdown cannot carry the %{part} of block %{number}, a %{type}, yet." =>
        gettext(
          "Read only: Markdown cannot carry the %{part} of block %{number}, a %{type}, yet.",
          part: "%{part}",
          number: "%{number}",
          type: "%{type}"
        ),
      "Read only: this callout has a body, which the editor cannot edit yet." =>
        gettext("Read only: this callout has a body, which the editor cannot edit yet."),
      "Reference" => gettext("Reference"),
      "registry-backed enum" => gettext("registry-backed enum"),
      "Remove" => gettext("Remove"),
      "Remove annotation" => gettext("Remove annotation"),
      "Remove object" => gettext("Remove object"),
      "Remove option %{n}" => gettext("Remove option %{n}", n: "%{n}"),
      "repeating list" => gettext("repeating list"),
      "rows and columns" => gettext("rows and columns"),
      "ruled group" => gettext("ruled group"),
      "run" => gettext("run"),
      "Run command" => gettext("Run command"),
      "Runbook step" => gettext("Runbook step"),
      "Save as master" => gettext("Save as master"),
      "Searching…" => gettext("Searching…"),
      "Secondary" => gettext("Secondary"),
      "Section" => gettext("Section"),
      "Select" => gettext("Select"),
      "Sheet" => gettext("Sheet"),
      "single-line value" => gettext("single-line value"),
      "Slug" => gettext("Slug"),
      "source" => gettext("source"),
      "stack" => gettext("stack"),
      "Some of the text was left out." => gettext("Some of the text was left out."),
      "Read as Markdown: some signs became formatting." =>
        gettext("Read as Markdown: some signs became formatting."),
      "Read as Markdown: a number changed." => gettext("Read as Markdown: a number changed."),
      "Read as Markdown: some signs became formatting, and a number changed." =>
        gettext("Read as Markdown: some signs became formatting, and a number changed."),
      "Nothing was pasted. This clipboard content cannot be represented here. Copy text or an image file to paste." =>
        gettext(
          "Nothing was pasted. This clipboard content cannot be represented here. Copy text or an image file to paste."
        ),
      # What the editor refuses: an edit, a paste, or a part of the paper it could not open.
      "Line breaks are not supported in this field yet. This edit was not applied." =>
        gettext("Line breaks are not supported in this field yet. This edit was not applied."),
      "Multiple paragraphs per list item are not supported yet. Use one paragraph followed by nested lists. This edit was not applied." =>
        gettext(
          "Multiple paragraphs per list item are not supported yet. Use one paragraph followed by nested lists. This edit was not applied."
        ),
      "This field edits one block. Add the next block with + Add block below. This edit was not applied." =>
        gettext(
          "This field edits one block. Add the next block with + Add block below. This edit was not applied."
        ),
      "A Figure keeps one content block. Enter cannot split or remove it." =>
        gettext("A Figure keeps one content block. Enter cannot split or remove it."),
      "A Figure keeps one content block. Paste one paragraph at a time; lists and blocks stay on the clipboard." =>
        gettext(
          "A Figure keeps one content block. Paste one paragraph at a time; lists and blocks stay on the clipboard."
        ),
      "This part of the paper could not open for editing. It is shown read-only; nothing in it was changed." =>
        gettext(
          "This part of the paper could not open for editing. It is shown read-only; nothing in it was changed."
        ),
      "Nothing was pasted. Pictures cannot be placed in this field." =>
        gettext("Nothing was pasted. Pictures cannot be placed in this field."),
      "Nothing was pasted. The clipboard has no plain text. Copy text to paste, or paste an image file without Shift." =>
        gettext(
          "Nothing was pasted. The clipboard has no plain text. Copy text to paste, or paste an image file without Shift."
        ),
      "Nothing was pasted. The clipboard contains both image files and formatted content or text. Paste text with %{keys}, or drag the image files into the editor separately." =>
        gettext(
          "Nothing was pasted. The clipboard contains both image files and formatted content or text. Paste text with %{keys}, or drag the image files into the editor separately.",
          keys: "%{keys}"
        ),
      "Nothing was pasted. The clipboard contains both image files and formatted content or text. Paste text with %{keys}." =>
        gettext(
          "Nothing was pasted. The clipboard contains both image files and formatted content or text. Paste text with %{keys}.",
          keys: "%{keys}"
        ),
      "This table contains content that cannot fit inside a table cell. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead." =>
        gettext(
          "This table contains content that cannot fit inside a table cell. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.",
          keys: "%{keys}"
        ),
      "This table has a caption that cannot be kept inside the table. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead." =>
        gettext(
          "This table has a caption that cannot be kept inside the table. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.",
          keys: "%{keys}"
        ),
      "This table has an empty row that cannot be represented. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead." =>
        gettext(
          "This table has an empty row that cannot be represented. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.",
          keys: "%{keys}"
        ),
      "Open-ended row spans cannot be kept. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead." =>
        gettext(
          "Open-ended row spans cannot be kept. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.",
          keys: "%{keys}"
        ),
      "This table has an irregular span layout that cannot be kept. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead." =>
        gettext(
          "This table has an irregular span layout that cannot be kept. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.",
          keys: "%{keys}"
        ),
      "This table has overlapping cells that cannot be kept. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead." =>
        gettext(
          "This table has overlapping cells that cannot be kept. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.",
          keys: "%{keys}"
        ),
      "Merged header cells are not supported. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead." =>
        gettext(
          "Merged header cells are not supported. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.",
          keys: "%{keys}"
        ),
      "Only a first header row or a first header column can be kept. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead." =>
        gettext(
          "Only a first header row or a first header column can be kept. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.",
          keys: "%{keys}"
        ),
      "This table has a cell spanning beyond its last row. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead." =>
        gettext(
          "This table has a cell spanning beyond its last row. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.",
          keys: "%{keys}"
        ),
      "This table contains unsupported cell structure. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead." =>
        gettext(
          "This table contains unsupported cell structure. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.",
          keys: "%{keys}"
        ),
      "This table contains nested paragraph structure that cannot be kept. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead." =>
        gettext(
          "This table contains nested paragraph structure that cannot be kept. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.",
          keys: "%{keys}"
        ),
      "Only a consistent first header column can be kept. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead." =>
        gettext(
          "Only a consistent first header column can be kept. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.",
          keys: "%{keys}"
        ),
      "A table cannot be nested inside another table. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead." =>
        gettext(
          "A table cannot be nested inside another table. Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.",
          keys: "%{keys}"
        ),
      "That change would remove protected Table content. Keep this cell as one non-empty text run." =>
        gettext(
          "That change would remove protected Table content. Keep this cell as one non-empty text run."
        ),
      # A table or a card body the server's version has locked.
      "This table can't be edited here right now. What you wrote is still here." =>
        gettext("This table can't be edited here right now. What you wrote is still here."),
      "This table can't be edited here right now." =>
        gettext("This table can't be edited here right now."),
      "The text in this card can't be edited here right now. What you wrote is still here." =>
        gettext(
          "The text in this card can't be edited here right now. What you wrote is still here."
        ),
      "The text in this card can't be edited here right now." =>
        gettext("The text in this card can't be edited here right now."),
      "This image has no stable ID yet. Try again after saving." =>
        gettext("This image has no stable ID yet. Try again after saving."),
      # A note in the canvas: its preview, and the names of its two fields.
      "Loading note preview (read-only)…" => gettext("Loading note preview (read-only)…"),
      "Note preview unavailable (read-only)." => gettext("Note preview unavailable (read-only)."),
      "Note lead (optional)" => gettext("Note lead (optional)"),
      "Note label" => gettext("Note label"),
      "A number or label in a list was changed or left out." =>
        gettext("A number or label in a list was changed or left out."),
      "The address of a link was left out." => gettext("The address of a link was left out."),
      "To paste it as plain text: undo the paste, then %{keys}." =>
        gettext("To paste it as plain text: undo the paste, then %{keys}.", keys: "%{keys}"),
      "Stage" => gettext("Stage"),
      "Start typing, or press / for blocks…" => gettext("Start typing, or press / for blocks…"),
      "Starters" => gettext("Starters"),
      "stat queries · chart · task board" => gettext("stat queries · chart · task board"),
      "Step" => gettext("Step"),
      "Steps" => gettext("Steps"),
      "steps · terminal · rollback callout" => gettext("steps · terminal · rollback callout"),
      "Strikethrough" => gettext("Strikethrough"),
      "String" => gettext("String"),
      "Structured" => gettext("Structured"),
      "Subscript (Ctrl+,)" => gettext("Subscript (Ctrl+,)"),
      "Summary" => gettext("Summary"),
      "Superscript (Ctrl+.)" => gettext("Superscript (Ctrl+.)"),
      "Table" => gettext("Table"),
      "Table columns" => gettext("Table columns"),
      "Table rows" => gettext("Table rows"),
      # The buttons in the Table's two rails: the label, then the name.
      "+ col" => gettext("+ col"),
      "Add column" => gettext("Add column"),
      "− col" => gettext("− col"),
      "Remove column" => gettext("Remove column"),
      "+ row" => gettext("+ row"),
      "Add row" => gettext("Add row"),
      "− row" => gettext("− row"),
      "Remove row" => gettext("Remove row"),
      "header" => gettext("header"),
      "Toggle header row" => gettext("Toggle header row"),
      "header col" => gettext("header col"),
      "Toggle header column" => gettext("Toggle header column"),
      "merge" => gettext("merge"),
      "Merge the selected cells (or with the cell to the right)" =>
        gettext("Merge the selected cells (or with the cell to the right)"),
      "merge ↓" => gettext("merge ↓"),
      "Merge with the cell below" => gettext("Merge with the cell below"),
      "split" => gettext("split"),
      "Split the merged cell" => gettext("Split the merged cell"),
      "Move column %{n} left" => gettext("Move column %{n} left", n: "%{n}"),
      "Move column %{n} right" => gettext("Move column %{n} right", n: "%{n}"),
      "Remove column %{n}" => gettext("Remove column %{n}", n: "%{n}"),
      "+ header" => gettext("+ header"),
      "Add header" => gettext("Add header"),
      "− header" => gettext("− header"),
      "Remove header" => gettext("Remove header"),
      "Move row %{n} up" => gettext("Move row %{n} up", n: "%{n}"),
      "Move row %{n} down" => gettext("Move row %{n} down", n: "%{n}"),
      "Remove row %{n}" => gettext("Remove row %{n}", n: "%{n}"),
      # The words in Steps and Tabs, and the name of the fleet text field.
      "Step title" => gettext("Step title"),
      "step title" => gettext("step title"),
      "Edit step title" => gettext("Edit step title"),
      "Remove this step" => gettext("Remove this step"),
      "+ step" => gettext("+ step"),
      "Tab label" => gettext("Tab label"),
      "tab title" => gettext("tab title"),
      "Remove this tab" => gettext("Remove this tab"),
      "+ tab" => gettext("+ tab"),
      "edit %{type} content" => gettext("edit %{type} content", type: "%{type}"),
      # The blocks the server paints: their names, then the button that opens their fields.
      "↪ arrayOf" => gettext("↪ arrayOf"),
      "↪ codelist" => gettext("↪ codelist"),
      "↪ composite" => gettext("↪ composite"),
      "↪ localizedText" => gettext("↪ localizedText"),
      "↪ paper-links" => gettext("↪ paper-links"),
      "↪ pre-gate-badge" => gettext("↪ pre-gate-badge"),
      "API endpoint" => gettext("API endpoint"),
      "Bar chart" => gettext("Bar chart"),
      "Code tabs" => gettext("Code tabs"),
      "Criteria progress" => gettext("Criteria progress"),
      "Gauge list" => gettext("Gauge list"),
      "Route" => gettext("Route"),
      "Task detail" => gettext("Task detail"),
      "Task board" => gettext("Task board"),
      "Roadmap" => gettext("Roadmap"),
      "Notes" => pgettext("block name", "Notes"),
      "Cards" => gettext("Cards"),
      "Pipeline" => gettext("Pipeline"),
      "Status legend" => gettext("Status legend"),
      "Terminal cast" => gettext("Terminal cast"),
      "Questionnaire" => gettext("Questionnaire"),
      "Stat" => gettext("Stat"),
      "Stats" => gettext("Stats"),
      "Stat grid" => gettext("Stat grid"),
      "Heatmap" => gettext("Heatmap"),
      "Duel" => gettext("Duel"),
      "Lineage" => gettext("Lineage"),
      "Block · %{type}" => gettext("Block · %{type}", type: "%{type}"),
      "%{block} — locked, part of the document template" =>
        gettext("%{block} — locked, part of the document template", block: "%{block}"),
      "Configure Cards" => gettext("Configure Cards"),
      "Configure Notes" => gettext("Configure Notes"),
      "Configure Stats" => gettext("Configure Stats"),
      "Configure Pipeline" => gettext("Configure Pipeline"),
      "Configure Heatmap" => gettext("Configure Heatmap"),
      "Configure Chart" => gettext("Configure Chart"),
      "Configure Duel" => gettext("Configure Duel"),
      "Configure Lineage" => gettext("Configure Lineage"),
      "Configure Task list" => gettext("Configure Task list"),
      "Configure Task detail" => gettext("Configure Task detail"),
      "Configure Task board" => gettext("Configure Task board"),
      "Configure Roadmap" => gettext("Configure Roadmap"),
      # The fields themselves: the hints, then the rows of a Duel and the stops of a Lineage.
      "Edit items as JSON — add / remove / reorder rows" =>
        gettext("Edit items as JSON — add / remove / reorder rows"),
      "Edit config as JSON — keys: %{keys}" =>
        gettext("Edit config as JSON — keys: %{keys}", keys: "%{keys}"),
      "Edit query — filter label + task id" => gettext("Edit query — filter label + task id"),
      "Edit each row — type in the empty row to add one, clear every field to remove it, pick a position to reorder. Kilde overrides the block's default source for that row." =>
        gettext(
          "Edit each row — type in the empty row to add one, clear every field to remove it, pick a position to reorder. Kilde overrides the block's default source for that row."
        ),
      "Edit each stop — type in the empty stop to add one, clear every field to remove it, pick a position to reorder. Kilde overrides the block's default source for that stop." =>
        gettext(
          "Edit each stop — type in the empty stop to add one, clear every field to remove it, pick a position to reorder. Kilde overrides the block's default source for that stop."
        ),
      "position of row %{n} of %{count}" =>
        gettext("position of row %{n} of %{count}", n: "%{n}", count: "%{count}"),
      "position of stop %{n} of %{count}" =>
        gettext("position of stop %{n} of %{count}", n: "%{n}", count: "%{count}"),
      "%{field} of row %{n}" => gettext("%{field} of row %{n}", field: "%{field}", n: "%{n}"),
      "%{field} of a new row" => gettext("%{field} of a new row", field: "%{field}"),
      "%{field} of stop %{n}" => gettext("%{field} of stop %{n}", field: "%{field}", n: "%{n}"),
      "%{field} of a new stop" => gettext("%{field} of a new stop", field: "%{field}"),
      "Label" => gettext("Label"),
      "Value" => gettext("Value"),
      "Value A" => gettext("Value A"),
      "Value B" => gettext("Value B"),
      "Delta" => gettext("Delta"),
      "Overline" => gettext("Overline"),
      "Body" => gettext("Body"),
      "Kilde" => gettext("Kilde"),
      # The columns in a Section, a tab without a label and a step's title.
      "1 col" => gettext("1 col"),
      "%{n} col" => gettext("%{n} col", n: "%{n}"),
      "Tab %{n}" => gettext("Tab %{n}", n: "%{n}"),
      "Edit step title: %{title}" => gettext("Edit step title: %{title}", title: "%{title}"),
      # A sheet, an embed, a block shown by its kind only, and a diff.
      "↪ (untitled)" => gettext("↪ (untitled)"),
      "↪ %{type}" => gettext("↪ %{type}", type: "%{type}", name: "%{name}"),
      "File tree" => gettext("File tree"),
      "Embed" => gettext("Embed"),
      "Diff" => pgettext("block name", "Diff"),
      # The − and + for a Section's columns.
      "Fewer columns" => gettext("Fewer columns"),
      "More columns" => gettext("More columns"),
      # A painted block with nothing in it, and the fields edited where the server painted them.
      "Nothing to show yet." => gettext("Nothing to show yet."),
      "Card body" => gettext("Card body"),
      "Note lead" => gettext("Note lead"),
      "Note body" => gettext("Note body"),
      "Stat value" => gettext("Stat value"),
      "Stat label" => gettext("Stat label"),
      "Stage kind" => gettext("Stage kind"),
      "Stage title" => gettext("Stage title"),
      "Stage detail" => gettext("Stage detail"),
      "Stage source" => gettext("Stage source"),
      "Entry kicker" => gettext("Entry kicker"),
      "Entry title" => gettext("Entry title"),
      "Entry body" => gettext("Entry body"),
      "Entry unit" => gettext("Entry unit"),
      "Entry value" => gettext("Entry value"),
      "Legend A" => gettext("Legend A"),
      "Legend B" => gettext("Legend B"),
      "Row delta" => gettext("Row delta"),
      "Row label" => gettext("Row label"),
      "Column label" => gettext("Column label"),
      "Chart caption" => gettext("Chart caption"),
      "Series label" => gettext("Series label"),
      "Question" => gettext("Question"),
      "Question note" => gettext("Question note"),
      "Option" => gettext("Option"),
      "File tree line %{n}" => gettext("File tree line %{n}", n: "%{n}"),
      "File tree legend" => gettext("File tree legend"),
      "Diff line %{n}" => gettext("Diff line %{n}", n: "%{n}"),
      # The fields on a picture, a diff and a file tree, and the button over a Card's picture.
      "alt text" => gettext("alt text"),
      "image alt text" => gettext("image alt text"),
      "image url" => gettext("image url"),
      "width px" => gettext("width px"),
      "image width in pixels" => gettext("image width in pixels"),
      "Unified diff" => pgettext("paper editor", "Unified diff"),
      "Edit diff" => gettext("Edit diff"),
      "Edit file tree" => gettext("Edit file tree"),
      "diff File" => gettext("diff File"),
      "diff Language" => gettext("diff Language"),
      "filetree Legend" => gettext("filetree Legend"),
      "Replace Card image" => gettext("Replace Card image"),
      "Replace Card image: %{alt}" => gettext("Replace Card image: %{alt}", alt: "%{alt}"),
      # A block carried in a column or a terminal.
      "· %{type} ·" => gettext("· %{type} ·", type: "%{type}", name: "%{name}"),
      # The fields on a Stage, the button that picks an image, and the link button over marked text.
      "kind" => gettext("kind"),
      "detail" => gettext("detail"),
      "files" => gettext("files"),
      "Select%{image}" => gettext("Select%{image}", image: "%{image}"),
      "link" => gettext("link"),
      # The slash menu: the blocks a field declares, and the masters, by size.
      "Blocks" => gettext("Blocks"),
      "custom block" => gettext("custom block"),
      "Master" => gettext("Master"),
      "%{title} (linked)" => gettext("%{title} (linked)", title: "%{title}"),
      "master" => gettext("master"),
      "master element" => gettext("master element"),
      "master widget" => gettext("master widget"),
      "master section" => gettext("master section"),
      "linked master" => gettext("linked master"),
      "linked master element" => gettext("linked master element"),
      "linked master widget" => gettext("linked master widget"),
      "linked master section" => gettext("linked master section"),
      "This is the header row. To remove it, first press \"header\" to make it a normal row." =>
        gettext(
          "This is the header row. To remove it, first press \"header\" to make it a normal row."
        ),
      "This cell spans several rows. Press \"split\" first, then remove the row." =>
        gettext("This cell spans several rows. Press \"split\" first, then remove the row."),
      "This cell spans several columns. Press \"split\" first, then remove the column." =>
        gettext("This cell spans several columns. Press \"split\" first, then remove the column."),
      "More than one row is selected. Put the cursor in the row to remove." =>
        gettext("More than one row is selected. Put the cursor in the row to remove."),
      "More than one column is selected. Put the cursor in the column to remove." =>
        gettext("More than one column is selected. Put the cursor in the column to remove."),
      "Without this column, one row would only have merged cells. Split them first, then remove the column." =>
        gettext(
          "Without this column, one row would only have merged cells. Split them first, then remove the column."
        ),
      "Tabs" => gettext("Tabs"),
      "Task list" => gettext("Task list"),
      "task list query filter" => gettext("task list query filter"),
      "Task list title" => gettext("Task list title"),
      "task list title" => gettext("task list title"),
      "Terminal" => gettext("Terminal"),
      "TeX" => gettext("TeX"),
      "TeX math" => gettext("TeX math"),
      "Text" => gettext("Text"),
      "timestamp value" => gettext("timestamp value"),
      "title" => gettext("title"),
      "Title" => gettext("Title"),
      "titled content tile" => gettext("titled content tile"),
      "to-do items" => gettext("to-do items"),
      "Toggle" => gettext("Toggle"),
      "Toggle Markdown source" => gettext("Toggle Markdown source"),
      "toggle summary" => gettext("toggle summary"),
      "true / false toggle" => gettext("true / false toggle"),
      "Try again" => gettext("Try again"),
      "Turn into" => gettext("Turn into"),
      "Turn into %{block}" => gettext("Turn into %{block}", block: "%{block}"),
      "Unbind property" => gettext("Unbind property"),
      "Type a command…" => gettext("Type a command…"),
      "Underline" => gettext("Underline"),
      "Unit" => gettext("Unit"),
      "upload or url" => gettext("upload or url"),
      "Upload failed: %{reason}" => gettext("Upload failed: %{reason}", reason: "%{reason}"),
      "no media uploader is connected" => gettext("no media uploader is connected"),
      "the uploader returned no url" => gettext("the uploader returned no url"),
      "Uploading…" => gettext("Uploading…"),
      "url-safe key" => gettext("url-safe key"),
      "value" => gettext("value"),
      "Video" => gettext("Video"),
      "video from a url" => gettext("video from a url"),
      "Video url" => gettext("Video url"),
      "video url" => gettext("video url"),
      "View" => gettext("View"),
      "Visual" => gettext("Visual"),
      "warn or info card" => gettext("warn or info card"),
      "Wikilink" => gettext("Wikilink"),
      "Write the highlighted quote…" => gettext("Write the highlighted quote…"),
      "Write the introduction…" => gettext("Write the introduction…"),
      "Write the quote…" => gettext("Write the quote…")
    })
    |> Jason.encode!()
  end

  # The Studio graph pane (bp-graph.js), keyed by the English it falls back to.
  def component_strings(:graph) do
    Jason.encode!(%{
      "Document blast-radius graph. Press Tab to enter, arrow keys to traverse." =>
        gettext("Document blast-radius graph. Press Tab to enter, arrow keys to traverse."),
      "Document graph" => gettext("Document graph"),
      "Couldn't load graph data" => gettext("Couldn't load graph data"),
      "No connections yet" => gettext("No connections yet"),
      "Zoom in" => gettext("Zoom in"),
      "Zoom out" => gettext("Zoom out"),
      "Fit to view" => gettext("Fit to view"),
      "Reset view" => gettext("Reset view"),
      "Types" => gettext("Types"),
      "Legend" => gettext("Legend"),
      "Full color" => gettext("Full color"),
      "Flow" => gettext("Flow"),
      "Search…" => gettext("Search…"),
      "Search the graph" => gettext("Search the graph"),
      "1 connection" => pgettext("graph", "1 connection"),
      "%{count} connections" => pgettext("graph", "%{count} connections", count: "%{count}"),
      "Broken reference: %{id} via %{via}" =>
        gettext("Broken reference: %{id} via %{via}", id: "%{id}", via: "%{via}"),
      "Broken reference: %{id}" => gettext("Broken reference: %{id}", id: "%{id}"),
      "Status: %{status}" => gettext("Status: %{status}", status: "%{status}"),
      "document" => gettext("document"),
      "active" => gettext("active"),
      "broken ref" => gettext("broken ref"),
      "broken reference" => gettext("broken reference"),
      "via %{via}" => gettext("via %{via}", via: "%{via}"),
      "Focused: %{title}. Connected to: %{names}." =>
        gettext("Focused: %{title}. Connected to: %{names}.",
          title: "%{title}",
          names: "%{names}"
        )
    })
  end

  # bp-rich-text-editor's toolbar, keyed by the English.
  def component_strings(:rich_text) do
    Jason.encode!(%{
      "Bold (mod+B)" => gettext("Bold (mod+B)"),
      "Italic (mod+I)" => gettext("Italic (mod+I)"),
      "Bold" => gettext("Bold"),
      "Italic" => gettext("Italic"),
      "Link" => gettext("Link"),
      "Link address" => gettext("Link address"),
      "Use a web, mail or phone address (https:, mailto:, tel:) or a path." =>
        gettext("Use a web, mail or phone address (https:, mailto:, tel:) or a path."),
      "Link type" => gettext("Link type"),
      "Internal" => gettext("Internal"),
      "External" => gettext("External"),
      "Link to a document" => gettext("Link to a document"),
      "Email" => gettext("Email"),
      "File (DAM)" => gettext("File (DAM)"),
      "Email address" => gettext("Email address"),
      "Filters / parameters (optional)" => gettext("Filters / parameters (optional)"),
      "Open in new tab" => gettext("Open in new tab"),
      "Choose file" => gettext("Choose file"),
      "No file chosen" => gettext("No file chosen"),
      "Set" => gettext("Set"),
      "Remove" => gettext("Remove"),
      "Underline" => gettext("Underline"),
      "Strikethrough" => gettext("Strikethrough"),
      "Paragraph" => gettext("Paragraph"),
      "Heading 2" => gettext("Heading 2"),
      "Heading 3" => gettext("Heading 3"),
      "Heading 4" => gettext("Heading 4"),
      "Heading 1" => gettext("Heading 1"),
      "Heading 5" => gettext("Heading 5"),
      "Heading 6" => gettext("Heading 6"),
      "Quote" => gettext("Quote"),
      "Code" => gettext("Code"),
      "Insert inline" => gettext("Insert inline"),
      "Insert inline…" => gettext("Insert inline…"),
      "Inserting…" => gettext("Inserting…"),
      "Bulleted list" => gettext("Bulleted list"),
      "Numbered list" => gettext("Numbered list"),
      "Insert block" => gettext("Insert block"),
      "Insert block…" => gettext("Insert block…"),
      "Inserting block…" => gettext("Inserting block…"),
      "Edit block" => gettext("Edit block")
    })
  end

  # bp-document-preview, keyed by the English.
  def component_strings(:document_preview) do
    Jason.encode!(%{
      "No document selected" => gettext("No document selected"),
      "Could not parse document JSON" => gettext("Could not parse document JSON"),
      "Untitled" => gettext("Untitled"),
      "Title" => gettext("Title"),
      "Type" => gettext("Type"),
      "Document ID" => gettext("Document ID"),
      "Contributors" => gettext("Contributors"),
      "Identifiers" => gettext("Identifiers"),
      "Blurb" => gettext("Blurb"),
      "Full content (JSON)" => gettext("Full content (JSON)")
    })
  end

  def component_strings(:reference) do
    Jason.encode!(%{
      "change" => gettext("Change"),
      "cancel" => gettext("Cancel"),
      "remove" => gettext("Remove"),
      # The desk's reference card: its "…" menu (TanStack's RefMenu).
      "reference_actions" => gettext("Reference actions"),
      "clear" => gettext("Clear"),
      "replace" => gettext("Replace"),
      # A card whose target no document holds (TanStack's `Unavailable`).
      "unavailable" => gettext("Document unavailable"),
      "not_found" => gettext("Not found"),
      "unavailable_why" =>
        gettext(
          "The referenced document does not exist (ID: %{id}). You can either remove the reference or replace it with another document.",
          id: "%{id}"
        ),
      "no_matches" => gettext("No matches"),
      "draft" => gettext("draft"),
      # The picker fills %{types} client-side (the joined ref-type set), so the
      # placeholder is handed through verbatim instead of bound here.
      "search" => gettext("Search %{types}…", types: "%{types}"),
      "documents" => gettext("documents"),
      # A context of its own: "1 result" is also a plural msgid elsewhere,
      # and the picker needs both forms with the slot left in.
      "one_result" => pgettext("reference picker", "1 result"),
      "n_results" => pgettext("reference picker", "%{count} results", count: "%{count}"),
      "recent" => gettext("Recent"),
      "popular" => gettext("Popular"),
      "no_matches_before" => gettext("No matches before"),
      "one_search" => pgettext("reference picker", "1 search"),
      "n_searches" => gettext("%{count} searches", count: "%{count}"),
      "one_doc" => pgettext("reference picker", "1 doc"),
      "n_docs" => gettext("%{count} docs", count: "%{count}")
    })
  end

  @doc """
  A validation finding in the CURRENT process locale (Gyldendal parity E7
  follow-up, friction #87). `Barkpark.Content.Validation` is kernel code with
  no Gettext, so its messages are stable English keys; the Studio translates
  them at the assign, once, before any render site sees them. A schema's own
  `"message"` (already the editor's language) and anything unrecognised pass
  through verbatim. The flat envelope's `"/path: msg"` form keeps its pointer.
  """
  @spec validation_message(String.t()) :: String.t()
  def validation_message("Required"), do: gettext("Required")

  def validation_message("Does not match required format"),
    do: gettext("Does not match required format")

  def validation_message(msg) when is_binary(msg) do
    cond do
      m = Regex.run(~r/^Must be at least (\d+) characters$/, msg) ->
        gettext("Must be at least %{min} characters", min: Enum.at(m, 1))

      m = Regex.run(~r/^Must be at most (\d+) characters$/, msg) ->
        gettext("Must be at most %{max} characters", max: Enum.at(m, 1))

      m = Regex.run(~r/^Must be at least (-?[\d.]+)$/, msg) ->
        gettext("Must be at least %{min}", min: Enum.at(m, 1))

      m = Regex.run(~r/^Must be at most (-?[\d.]+)$/, msg) ->
        gettext("Must be at most %{max}", max: Enum.at(m, 1))

      m = Regex.run(~r/^(\/[^:]*): (.+)$/s, msg) ->
        Enum.at(m, 1) <> ": " <> validation_message(Enum.at(m, 2))

      true ->
        msg
    end
  end

  def validation_message(other), do: other

  @doc """
  `validation_message/1` over a whole findings tree as `Validation.check_tree/3`
  returns it: field → list, or field → `%{__self__: list, "sub" => …, 1 => …}`.
  Shape-preserving; an empty map stays an empty map.
  """
  @spec localize_findings(map() | list()) :: map() | list()
  def localize_findings(list) when is_list(list), do: Enum.map(list, &validation_message/1)

  def localize_findings(map) when is_map(map),
    do: Map.new(map, fn {k, v} -> {k, localize_findings(v)} end)

  def localize_findings(other), do: other
end

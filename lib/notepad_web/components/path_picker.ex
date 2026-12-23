defmodule NotepadWeb.PathPicker do
  @moduledoc """
  A folder or file field for backup, restore and export.

  Inside the desktop window a "Browse…" button opens the system's own file
  dialog (Tauri's dialog plugin). Plugged-in USB drives are offered as
  one-click choices. The path can always be typed as well, which is how the
  field works in a plain browser during development.
  """
  use Phoenix.Component

  import NotepadWeb.CoreComponents

  attr :field, Phoenix.HTML.FormField, required: true
  attr :label, :string, required: true
  attr :kind, :string, default: "folder", values: ~w(folder file)
  attr :drives, :list, default: []
  attr :placeholder, :string, default: nil

  def path_picker(assigns) do
    ~H"""
    <div class="field">
      <label for={@field.id} class="field-label">{@label}</label>
      <div class="flex gap-2">
        <input
          type="text"
          id={@field.id}
          name={@field.name}
          value={@field.value}
          placeholder={@placeholder}
          spellcheck="false"
          autocomplete="off"
          class="input input-mono min-w-0 flex-1"
        />
        <button
          type="button"
          id={"#{@field.id}-browse"}
          phx-hook=".PathPicker"
          data-target={@field.id}
          data-kind={@kind}
          data-title={@label}
          class="btn hidden shrink-0"
        >
          <.icon name={
            if @kind == "file", do: "hero-document-magnifying-glass", else: "hero-folder-open"
          } /> Browse…
        </button>
      </div>
      <div :if={@drives != []} class="mt-1 flex flex-wrap items-center gap-1.5">
        <span class="text-[12px] text-ink-3">USB drives:</span>
        <button
          :for={drive <- @drives}
          type="button"
          phx-click={
            Phoenix.LiveView.JS.dispatch("notepad:set-path",
              to: "##{@field.id}",
              detail: %{path: drive.path}
            )
          }
          class="btn btn-xs"
        >
          <.icon name="hero-server-stack-mini" /> {drive.name}
        </button>
      </div>
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".PathPicker">
      // Opens the native file dialog when running inside the Tauri window.
      function setPath(input, path) {
        input.value = path
        input.dispatchEvent(new Event("input", {bubbles: true}))
      }

      async function openDialog(options) {
        const tauri = window.__TAURI__
        if (tauri?.dialog?.open) return tauri.dialog.open(options)
        return tauri.core.invoke("plugin:dialog|open", {options})
      }

      export default {
        mounted() {
          const input = document.getElementById(this.el.dataset.target)
          if (!input._notepadListener) {
            input._notepadListener = true
            input.addEventListener("notepad:set-path", e => setPath(input, e.detail.path))
          }
          if (!window.__TAURI__) return
          this.el.classList.remove("hidden")
          this.el.addEventListener("click", async () => {
            const kind = this.el.dataset.kind
            const options = {title: this.el.dataset.title, multiple: false, directory: kind === "folder"}
            // Without the quotes of a pasted path, as typed_path/1 does.
            const start = input.value.trim().replace(/^"(.*)"$/, "$1")
            if (start) options.defaultPath = start
            if (kind === "file") options.filters = [{name: "OSNotepad backup", extensions: ["npbak"]}]
            try {
              const path = await openDialog(options)
              if (typeof path === "string" && path) setPath(input, path)
            } catch (err) {
              console.error("dialog failed", err)
            }
          })
        },
        // A re-render puts the server's "hidden" class back; show the button again.
        updated() {
          if (window.__TAURI__) this.el.classList.remove("hidden")
        }
      }
    </script>
    """
  end

  @doc """
  The path typed or pasted into the field, without the spaces around it and
  without the quotes that "Copy as path" in Windows File Explorer puts around
  it. A full path never starts with a quote, so no real name is changed.

      iex> NotepadWeb.PathPicker.typed_path(~s( "E:\\\\My notes" ))
      "E:\\\\My notes"
      iex> NotepadWeb.PathPicker.typed_path(~s(/media/uma/5" disk))
      ~s(/media/uma/5" disk)
  """
  @spec typed_path(String.t() | nil) :: String.t()
  def typed_path(text) do
    text = String.trim(text || "")

    case Regex.run(~r/\A"(.*)"\z/su, text) do
      [_, path] -> String.trim(path)
      nil -> text
    end
  end
end

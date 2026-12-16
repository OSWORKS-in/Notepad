defmodule NotepadWeb.FlashTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias NotepadWeb.CoreComponents

  defp toast(kind) do
    render_component(&CoreComponents.flash/1, kind: kind, flash: %{to_string(kind) => "Saved."})
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(".toast")
  end

  test "the toast's hook is the registered (module-qualified) colocated hook" do
    # A computed phx-hook is not qualified, so it would name no hook at all.
    assert LazyHTML.attribute(toast(:info), "phx-hook") == [
             "NotepadWeb.CoreComponents.AutoDismiss"
           ]
  end

  test "success notices close themselves; errors stay until closed" do
    assert LazyHTML.attribute(toast(:info), "data-auto-dismiss") == [""]
    assert LazyHTML.attribute(toast(:error), "data-auto-dismiss") == []
  end
end

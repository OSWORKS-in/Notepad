# The PDF tests need the PDF tool (cargo build --release -p osworks-notepad-pdf
# in src-tauri); without it they are left out.
exclude = if Notepad.Export.pdf_available?(), do: [], else: [:pdf_tool]

ExUnit.start(exclude: exclude)
Ecto.Adapters.SQL.Sandbox.mode(Notepad.Repo, :manual)

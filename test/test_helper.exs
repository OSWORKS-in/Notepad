# The PDF tests need the PDF tool (cargo build --release -p osnotepad-pdf
# in src-tauri); without it they are left out.
exclude = if Notepad.Export.pdf_available?(), do: [], else: [:pdf_tool]

# How long a test waits for a background task, such as a backup or an export,
# before it fails. The default, 100 ms, is too short for a busy GitHub computer.
# A test goes on as soon as the task is done, so this makes no run slower.
ExUnit.start(exclude: exclude, assert_receive_timeout: 5_000)
Ecto.Adapters.SQL.Sandbox.mode(Notepad.Repo, :manual)

defmodule Notepad.Export do
  @moduledoc """
  CSV export of notes (FR-18). An Admin exports every note; a User exports
  their own. The file is UTF-8 with a byte-order mark, so spreadsheet programs
  show the rupee sign and Indian scripts correctly.
  """

  import Ecto.Query
  alias Notepad.{Audit, Authz, Backup, LocalTime, Money, Notes, Repo}

  NimbleCSV.define(Notepad.Export.CSV, separator: ",", escape: "\"", line_separator: "\r\n")

  @header ["Note ID", "Title", "Owner", "Amount (Rs)", "Created", "Updated", "Body"]

  @doc "Writes the actor's visible notes to a CSV file in `dir` and returns its path."
  @spec export_notes(Notepad.Accounts.User.t(), String.t()) ::
          {:ok, %{path: String.t(), count: non_neg_integer()}} | {:error, :forbidden | String.t()}
  def export_notes(actor, dir) do
    with :ok <- Authz.authorize(actor, :export_notes),
         :ok <- Backup.check_folder(dir) do
      path = Path.join(dir, "notepad-poc-notes-#{LocalTime.file_stamp()}.csv")
      tmp = path <> ".part"

      query =
        from n in Notes.visible_to(actor),
          join: o in assoc(n, :owner),
          order_by: [desc: n.updated_at, desc: n.id],
          select: {n, o.username}

      try do
        {:ok, count} =
          File.open!(tmp, [:write, :binary, :utf8], fn io ->
            IO.write(io, "﻿")
            IO.write(io, Notepad.Export.CSV.dump_to_iodata([@header]))

            Repo.transaction(
              fn ->
                query
                |> Repo.stream(max_rows: 500)
                |> Enum.reduce(0, fn {note, owner}, count ->
                  IO.write(io, Notepad.Export.CSV.dump_to_iodata([row(note, owner)]))
                  count + 1
                end)
              end,
              timeout: :infinity
            )
          end)

        File.rename!(tmp, path)

        Audit.log(actor, "export",
          details: %{"file" => Path.basename(path), "folder" => dir, "count" => count}
        )

        {:ok, %{path: path, count: count}}
      rescue
        e in File.Error ->
          File.rm(tmp)
          {:error, "The file could not be written (#{:file.format_error(e.reason)})."}
      end
    end
  end

  defp row(note, owner) do
    [
      Integer.to_string(note.id),
      safe(note.title),
      safe(owner),
      Money.to_input(note.amount_paise),
      LocalTime.format(note.inserted_at),
      LocalTime.format(note.updated_at),
      safe(note.body)
    ]
  end

  # A cell starting with = + - @ can run as a formula in a spreadsheet program;
  # a leading apostrophe makes it plain text.
  defp safe(<<c, _::binary>> = text) when c in ~c"=+-@\t\r", do: "'" <> text
  defp safe(text), do: text || ""
end

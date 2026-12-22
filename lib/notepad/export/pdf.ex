defmodule Notepad.Export.Pdf do
  @moduledoc false
  # PDF: made by `osworks-notepad-pdf`, a small Typst runner built with
  # Notepad (src-tauri/pdf), from the template priv/pdf/note.typ.
  #
  # Each note gets a folder of its own holding note.json and its pictures; the
  # tool is run once for a batch of notes, so it loads the fonts only once.
  # The note's text goes in as JSON data and is never read as Typst markup.

  require Logger
  alias Notepad.Export.{Image, Item, Restore}

  # A4 less 2 cm margins, in points.
  @text_width 481.89
  @default_width 300
  @timeout :timer.minutes(5)

  @doc "Whether this copy of Notepad has the PDF tool."
  @spec available?() :: boolean()
  def available?, do: File.regular?(tool())

  @doc """
  Writes one PDF per item. `jobs` is a list of `{item, output_path}`; `work`
  is a private folder for the notes' working files.
  """
  @spec write([{Item.t(), String.t()}], String.t()) :: :ok | {:error, String.t()}
  def write([], _work), do: :ok

  def write(jobs, work) do
    if available?() do
      run(jobs, work)
    else
      {:error, "PDF export is not available in this copy of Notepad."}
    end
  end

  defp run(jobs, work) do
    specs =
      for {{item, output}, i} <- Enum.with_index(jobs) do
        dir = Path.join(work, "pdf-#{i}")
        File.mkdir_p!(Path.join(dir, "img"))
        File.write!(Path.join(dir, Restore.pdf_name()), Restore.json(item))
        File.write!(Path.join(dir, "note.json"), Jason.encode_to_iodata!(note_json(item, dir)))
        %{"dir" => dir, "output" => output}
      end

    jobs_file = Path.join(work, "jobs.json")
    File.write!(jobs_file, Jason.encode_to_iodata!(specs))

    args = ["--template", template(), "--fonts", fonts(), "--jobs", jobs_file]

    task = Task.async(fn -> System.cmd(tool(), args, stderr_to_stdout: true) end)

    result =
      case Task.yield(task, @timeout) || Task.shutdown(task, :brutal_kill) do
        {:ok, {_out, 0}} ->
          :ok

        {:ok, {out, _status}} ->
          Logger.warning("PDF export failed: #{String.slice(out, 0, 2000)}")
          {:error, "The PDF could not be made. Please try again, or export to Word instead."}

        _ ->
          {:error, "Making the PDF took too long. Try fewer notes at a time."}
      end

    for spec <- specs, do: File.rm_rf(spec["dir"])
    File.rm(jobs_file)
    result
  end

  defp note_json(item, dir) do
    %{
      "title" => Item.title(item),
      "meta" => Item.meta(item),
      "footer" => item |> Item.title() |> String.slice(0, 60),
      "content" => images(item.doc, item, dir),
      "restore" => Restore.pdf_name()
    }
  end

  # Pictures: written beside note.json, their src made the file's name and
  # their width set in points (96 pixels to the inch), no wider than the page.
  defp images(%{"type" => "image", "attrs" => attrs} = node, item, dir) do
    with %{} = asset <- Item.asset(item, attrs),
         {:ok, ext} <- extension(asset.data) do
      file = "img/#{asset.id}.#{ext}"
      path = Path.join(dir, file)
      unless File.exists?(path), do: File.write!(path, asset.data)

      width =
        case Image.size(asset.data) do
          {:ok, {w, _h}} -> min(w * 0.75, @text_width)
          :error -> @default_width
        end

      %{node | "attrs" => Map.merge(attrs, %{"src" => file, "width" => width})}
    else
      _ -> %{"type" => "paragraph"}
    end
  end

  defp images(%{"content" => children} = node, item, dir) when is_list(children) do
    %{node | "content" => Enum.map(children, &images(&1, item, dir))}
  end

  defp images(node, _item, _dir), do: node

  defp extension(data) do
    case Notepad.Notes.image_type(data) do
      {:ok, "image/" <> type} -> {:ok, if(type == "jpeg", do: "jpg", else: type)}
      _ -> :error
    end
  end

  # In an installed copy the tool sits beside the release's start script;
  # in development it is where cargo builds it (config :notepad, :pdf_tool).
  @doc false
  def tool do
    exe = if match?({:win32, _}, :os.type()), do: ".exe", else: ""

    case System.get_env("RELEASE_ROOT") do
      root when is_binary(root) and root != "" ->
        Path.join([root, "bin", "osworks-notepad-pdf" <> exe])

      _ ->
        (Application.get_env(:notepad, :pdf_tool) || "osworks-notepad-pdf") <> exe
    end
  end

  defp template, do: Application.app_dir(:notepad, "priv/pdf/note.typ")
  defp fonts, do: Application.app_dir(:notepad, "priv/static/fonts")
end

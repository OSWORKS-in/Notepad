defmodule Notepad.PretendWindow do
  @moduledoc """
  Stands in for the desktop window on Windows, which opens the person's folders for
  the backend (`Notepad.UserFiles`). It talks to the backend over the same channel
  as src-tauri/src/files.rs. The test gets each request as `{:window, request}`.
  """

  @doc """
  Starts the window, the channel and `Notepad.UserFiles.Window`, for one test that
  is not async. `answer` can answer a request itself; `:default` does what the real
  window does. Returns the handover folder.
  """
  def start(answer \\ fn _request -> :default end) do
    dir = Notepad.Fixtures.tmp_folder("handover")
    for name <- ["in", "out"], do: File.mkdir_p!(Path.join(dir, name))
    Application.put_env(:notepad, :handover_dir, dir)
    ExUnit.Callbacks.on_exit(fn -> Application.delete_env(:notepad, :handover_dir) end)

    {:ok, listen} = :gen_tcp.listen(0, [:binary, packet: 4, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listen)
    test = self()
    ExUnit.Callbacks.start_supervised!({Task, fn -> run(listen, test, answer) end})

    ExUnit.Callbacks.start_supervised!(
      {ElixirKit.PubSub, connect: "tcp://127.0.0.1:#{port}", on_exit: fn -> :ok end}
    )

    ExUnit.Callbacks.start_supervised!(Notepad.UserFiles.Window)
    dir
  end

  defp run(listen, test, answer) do
    {:ok, socket} = :gen_tcp.accept(listen)
    loop(socket, test, answer)
  end

  defp loop(socket, test, answer) do
    with {:ok, <<5, "files", json::binary>>} <- :gen_tcp.recv(socket, 0) do
      request = Jason.decode!(json)
      send(test, {:window, Map.delete(request, "id")})

      reply =
        case answer.(request) do
          :default -> do_it(request)
          reply -> reply
        end

      # An answer to something never asked, and one that is no JSON, change nothing.
      for payload <- [
            Jason.encode!(%{id: 0, ok: "wrong"}),
            "{",
            Jason.encode!(Map.put(reply, :id, request["id"]))
          ],
          do: :ok = :gen_tcp.send(socket, <<10, "files-done", payload::binary>>)

      loop(socket, test, answer)
    end
  end

  defp do_it(%{"do" => "places"}),
    do: %{ok: %{home: "C:\\Users\\uma", drives: [%{name: "E:", path: "E:/"}]}}

  defp do_it(%{"do" => "check", "folder" => folder}),
    do: if(File.dir?(folder), do: %{ok: nil}, else: %{error: "enoent"})

  defp do_it(%{"do" => "save", "from" => from, "folder" => folder, "name" => name}) do
    path = Notepad.UserFiles.unique_path(Path.join(folder, name))
    File.cp!(from, path)
    %{ok: Path.basename(path)}
  end

  defp do_it(%{"do" => "open", "path" => path, "to" => to}) do
    case File.cp(path, to) do
      :ok -> %{ok: nil}
      {:error, reason} -> %{error: to_string(reason)}
    end
  end
end

defmodule Notepad.UserFiles.Window do
  @moduledoc false
  # Asks the desktop window to do something with the person's files (Windows; see
  # Notepad.UserFiles). A request goes out on the topic "files" and its answer
  # comes back on "files-done", both as JSON with the same id. The other side is
  # src-tauri/src/files.rs.

  use GenServer
  require Logger

  # How long to wait for an answer that needs no copying. A network drive that is
  # gone can keep Windows busy for a while.
  @timeout to_timeout(second: 20)

  # The errors the window names, as Erlang calls them.
  @reasons Map.new(~w(enoent eacces enospc erofs efbig eio)a, &{Atom.to_string(&1), &1})

  # Starts only when the window does this work.
  def start_link(_opts) do
    if Notepad.UserFiles.window?(),
      do: GenServer.start_link(__MODULE__, nil, name: __MODULE__),
      else: :ignore
  end

  @doc false
  @spec ask(map(), timeout()) :: {:ok, term()} | {:error, File.posix()}
  def ask(request, timeout \\ @timeout) do
    GenServer.call(__MODULE__, {:ask, request}, timeout)
  catch
    :exit, reason ->
      Logger.error("the window did not answer (#{request.do}): #{inspect(reason)}")
      {:error, :eio}
  end

  @impl true
  def init(nil) do
    :ok = ElixirKit.PubSub.subscribe("files-done")
    {:ok, %{next: 1, waiting: %{}}}
  end

  @impl true
  def handle_call({:ask, request}, from, %{next: id} = state) do
    ElixirKit.PubSub.broadcast("files", Jason.encode!(Map.put(request, :id, id)))
    {:noreply, %{state | next: id + 1, waiting: Map.put(state.waiting, id, from)}}
  end

  @impl true
  def handle_info(answer, state) when is_binary(answer) do
    with {:ok, %{"id" => id} = answer} <- Jason.decode(answer),
         {from, waiting} when from != nil <- Map.pop(state.waiting, id) do
      GenServer.reply(from, result(answer))
      {:noreply, %{state | waiting: waiting}}
    else
      _ -> {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp result(%{"error" => reason}), do: {:error, Map.get(@reasons, reason, :eio)}
  defp result(answer), do: {:ok, answer["ok"]}
end

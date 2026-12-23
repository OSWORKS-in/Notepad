defmodule Notepad.Desktop do
  @moduledoc """
  The link between the backend and the Tauri desktop shell.

  When the backend was started by the shell, `ElixirKit.PubSub` is connected.
  This process then tells the shell which port the web server really listens
  on (the release binds port 0, so the OS picks a free one) and stops the
  backend when the shell asks it to.

  The "ready" message also carries the launch token the shell gave us. The
  shell opens its window only when the token matches, so another local
  program that connects to the shell's PubSub port first cannot point the
  window at a server of its own.

  When the backend runs on its own (tests, `mix phx.server`), it does nothing.
  """

  use GenServer
  require Logger

  @doc false
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    if Process.whereis(ElixirKit.PubSub) do
      ElixirKit.PubSub.subscribe("shutdown")
      {:ok, port} = port()
      token = Application.get_env(:notepad, :launch_token)
      ElixirKit.PubSub.broadcast("ready", Jason.encode!(%{port: port, token: token}))
      Logger.info("desktop shell connected; web server on 127.0.0.1:#{port}")
      {:ok, %{port: port}}
    else
      :ignore
    end
  end

  @impl true
  def handle_info("shutdown", state) do
    Logger.info("desktop shell asked the backend to stop")
    System.stop()
    {:noreply, state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  @doc """
  The desktop's system: `"windows"`, `"macos"` or `"linux"`. The backend always
  runs on the computer whose window shows it, so its own system is the answer.
  """
  @spec os() :: String.t()
  def os, do: os_name(:os.type())

  @doc false
  def os_name({:win32, _}), do: "windows"
  def os_name({:unix, :darwin}), do: "macos"
  def os_name({:unix, _}), do: "linux"

  @doc "Returns the port the web server is listening on."
  @spec port() :: {:ok, :inet.port_number()} | {:error, term()}
  def port do
    case NotepadWeb.Endpoint.server_info(:http) do
      {:ok, {_ip, port}} -> {:ok, port}
      other -> {:error, other}
    end
  end
end

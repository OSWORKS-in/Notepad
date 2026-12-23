defmodule NotepadWeb.DesktopGuard do
  @moduledoc """
  Lets only the app's own window use the web server (NFR-08).

  The Tauri shell starts the backend with a random one-time launch token and
  opens its window at `/desktop/auth?t=<token>`. That first request uses up the
  token and gets an encrypted session cookie tied to this run of the backend
  (the "boot id"). From then on every request, and every live connection, must
  carry that cookie. A web browser pointed at the same port has no cookie and
  gets "403 Forbidden".

  Also refused: requests whose `Host` header is not `127.0.0.1:<port>` (blocks
  DNS-rebinding pages) and live connections from any other origin.

  The guard is off in development and tests (`config :notepad, :desktop_guard`).
  The app's own sign-in is the real access control; the guard keeps the app
  out of reach of web pages and browsers.
  """

  @behaviour Plug

  import Plug.Conn
  require Logger

  @session_key "desktop"

  @doc "Sets up this run's boot id and token state. Called once at startup."
  @spec setup() :: :ok
  def setup do
    :persistent_term.put({__MODULE__, :boot_id}, Base.url_encode64(:crypto.strong_rand_bytes(18)))
    :persistent_term.put({__MODULE__, :token_used}, :atomics.new(1, []))
    :ok
  end

  @doc "True when the guard is switched on."
  @spec enabled?() :: boolean()
  def enabled?, do: Application.get_env(:notepad, :desktop_guard, false) == true

  @doc "The session key the guard sets."
  def session_key, do: @session_key

  @doc "This run's boot id."
  @spec boot_id() :: String.t()
  def boot_id, do: :persistent_term.get({__MODULE__, :boot_id})

  @doc """
  Uses up the launch token. True only for the right token, and only once.
  """
  @spec consume_token(term()) :: boolean()
  def consume_token(given) when is_binary(given) do
    expected = Application.get_env(:notepad, :launch_token)

    is_binary(expected) and byte_size(expected) >= 32 and
      Plug.Crypto.secure_compare(given, expected) and
      :atomics.compare_exchange(:persistent_term.get({__MODULE__, :token_used}), 1, 0, 1) == :ok
  end

  def consume_token(_), do: false

  @doc "True when a session belongs to the app window of this run."
  @spec window_session?(map()) :: boolean()
  def window_session?(session) when is_map(session) do
    not enabled?() or session[@session_key] == boot_id()
  end

  @doc """
  The `check_origin` function for live connections: only
  `http://127.0.0.1:<our port>` is accepted.
  """
  @spec valid_origin?(URI.t()) :: boolean()
  def valid_origin?(%URI{scheme: "http", host: "127.0.0.1", port: port}) do
    port == our_port()
  end

  def valid_origin?(_uri), do: false

  defp our_port do
    case NotepadWeb.Endpoint.server_info(:http) do
      {:ok, {_ip, port}} -> port
      _ -> nil
    end
  end

  ## Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    if enabled?(), do: guard(conn), else: conn
  end

  defp guard(conn) do
    cond do
      conn.host != "127.0.0.1" or conn.port != our_port() ->
        deny(conn, "wrong host #{inspect(conn.host)}")

      conn.request_path == "/desktop/auth" ->
        conn

      conn |> fetch_session() |> get_session(@session_key) == boot_id() ->
        conn

      true ->
        deny(conn, "no window session")
    end
  end

  defp deny(conn, reason) do
    Logger.warning("desktop guard refused #{conn.method} #{conn.request_path}: #{reason}")

    conn
    |> put_resp_content_type("text/plain")
    |> send_resp(403, "Forbidden. OSNotepad can only be used from its own window.\n")
    |> halt()
  end
end

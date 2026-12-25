defmodule Notepad.RegistrationStub do
  @moduledoc """
  A stand-in for the OSWORKS registration service (docs/registration-api.md),
  answering through `Req.Test`, so no test touches the network.

  State lives in an Agent so LiveView processes can use it too (after
  `allow/1`). `set/3` switches behaviour: `offline: true` refuses every call,
  `key_offline: true` refuses only the key's email (CR-C4), and `key_held_by: pid`
  makes that email slow: `pid` gets `{:key_email, ref}` and the service answers
  only after `release/1`.
  """

  alias Notepad.Registration.Client

  @code "123456"
  def code, do: @code

  @doc "Starts the fake service for the calling test."
  def start do
    agent =
      ExUnit.Callbacks.start_supervised!(
        {Agent,
         fn ->
           %{
             offline: false,
             key_offline: false,
             key_held_by: nil,
             tries: 5,
             token: "tok-" <> Integer.to_string(System.unique_integer([:positive])),
             registered: false,
             emails: [],
             keys: [],
             calls: []
           }
         end},
        id: __MODULE__
      )

    Req.Test.stub(Client, &handle(agent, &1))
    agent
  end

  @doc "Lets another process (a LiveView) use the fake service."
  def allow(pid), do: Req.Test.allow(Client, self(), pid)

  def set(agent, key, value), do: Agent.update(agent, &Map.put(&1, key, value))

  @doc "Lets a slow email, announced as `{:key_email, ref}`, finish."
  def release({pid, ref}), do: send(pid, {:release, ref})

  @doc "Support deletes the registration on the service (SV-06, SV-08)."
  def support_delete(agent), do: set(agent, :registered, false)
  def get(agent, key), do: Agent.get(agent, &Map.fetch!(&1, key))

  @doc "The keys the service was asked to email, oldest first."
  def keys(agent), do: agent |> get(:keys) |> Enum.reverse()

  @doc "Every request body seen, oldest first: `{method, path, body}`."
  def calls(agent), do: agent |> get(:calls) |> Enum.reverse()

  defp handle(agent, conn) do
    state = Agent.get(agent, & &1)
    {:ok, raw, conn} = Plug.Conn.read_body(conn)
    body = if raw == "", do: %{}, else: Jason.decode!(raw)
    bearer = bearer(conn)
    Agent.update(agent, &%{&1 | calls: [{conn.method, conn.request_path, body} | &1.calls]})

    cond do
      state.offline ->
        Req.Test.transport_error(conn, :econnrefused)

      true ->
        route(agent, state, conn, conn.method, conn.request_path, body, bearer)
    end
  end

  defp route(agent, state, conn, "POST", "/api/v1/registrations", body, _bearer) do
    if state.registered do
      reply(conn, 409, %{error: "already_registered"})
    else
      Agent.update(agent, &%{&1 | tries: 5, emails: [body["email"] | &1.emails]})
      reply(conn, 202, %{status: "code_sent"})
    end
  end

  defp route(agent, state, conn, "POST", "/api/v1/registrations/verify", body, bearer) do
    cond do
      state.tries <= 0 ->
        reply(conn, 410, %{error: "code_expired"})

      body["code"] != @code ->
        left = state.tries - 1
        Agent.update(agent, &%{&1 | tries: left})

        if left == 0,
          do: reply(conn, 410, %{error: "code_expired"}),
          else: reply(conn, 422, %{error: "wrong_code", tries_left: left})

      bearer ->
        if bearer == state.token,
          do: reply(conn, 200, %{status: "email_changed"}),
          else: reply(conn, 401, %{error: "bad_token"})

      true ->
        Agent.update(agent, &%{&1 | registered: true})
        reply(conn, 200, %{token: state.token})
    end
  end

  defp route(agent, state, conn, "POST", "/api/v1/registrations/key", body, bearer) do
    if state.key_held_by do
      ref = make_ref()
      send(state.key_held_by, {:key_email, {self(), ref}})

      receive do
        {:release, ^ref} -> :ok
      end
    end

    cond do
      state.key_offline -> Req.Test.transport_error(conn, :timeout)
      not state.registered or bearer != state.token -> reply(conn, 401, %{error: "bad_token"})
      true -> Agent.update(agent, &%{&1 | keys: [body["key"] | &1.keys]}) && reply(conn, 202, %{})
    end
  end

  defp route(agent, state, conn, "POST", "/api/v1/registrations/email", body, bearer) do
    if bearer == state.token do
      Agent.update(agent, &%{&1 | tries: 5, emails: [body["email"] | &1.emails]})
      reply(conn, 202, %{status: "code_sent"})
    else
      reply(conn, 401, %{error: "bad_token"})
    end
  end

  # Like the real service: the token is checked first, so a registration that
  # is gone (unregistered, or deleted by support) answers 401.
  defp route(agent, state, conn, "DELETE", "/api/v1/registrations", _body, bearer) do
    if state.registered and bearer == state.token do
      Agent.update(agent, &%{&1 | registered: false})
      Plug.Conn.send_resp(conn, 204, "")
    else
      reply(conn, 401, %{error: "bad_token"})
    end
  end

  defp route(_agent, _state, conn, _method, _path, _body, _bearer),
    do: reply(conn, 404, %{error: "not_found"})

  defp reply(conn, status, body), do: conn |> Plug.Conn.put_status(status) |> Req.Test.json(body)

  defp bearer(conn) do
    case Plug.Conn.get_req_header(conn, "authorization") do
      ["Bearer " <> token] -> token
      _ -> nil
    end
  end
end

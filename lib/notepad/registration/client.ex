defmodule Notepad.Registration.Client do
  @moduledoc """
  Talks to the OSWORKS registration service, the app's only network use
  (change request B and C, SV-01 to SV-07). One function per call of the API;
  see `docs/registration-api.md`.

  Every result is plain: `:ok` or `{:ok, map}`, or an error the screens can
  explain. A connection that fails is `{:error, :offline}` (CR-B7). Bodies,
  which carry the email address, codes and keys, are never logged.
  """

  @timeout :timer.seconds(10)
  @key_timeout :timer.minutes(2)

  @type error ::
          :offline
          | :bad_token
          | :not_found
          | :already_registered
          | :code_expired
          | {:wrong_code, non_neg_integer()}
          | {:rate_limited, non_neg_integer()}
          | :invalid
          | :service_error

  @doc "Starts a registration: the service emails a 6-digit code (CR-B3)."
  @spec start(map()) :: :ok | {:error, error()}
  def start(%{} = body), do: request(:post, "/api/v1/registrations", body, nil) |> to_ok()

  @doc """
  Checks a code. The first verification returns the install's token (SV-03);
  for an email change (with `token`) it returns `:ok`.
  """
  @spec verify(String.t(), String.t(), String.t() | nil) ::
          {:ok, String.t()} | :ok | {:error, error()}
  def verify(install_id, code, token) do
    case request(
           :post,
           "/api/v1/registrations/verify",
           %{install_id: install_id, code: code},
           token
         ) do
      {:ok, %{"token" => new_token}} when is_binary(new_token) -> {:ok, new_token}
      {:ok, _} -> :ok
      error -> error
    end
  end

  @doc """
  Asks the service to email the recovery key; it does not keep it (SV-02).

  The service answers only once the mail server has taken the email, which can
  be slow, so this waits up to 2 minutes. Giving up sooner would send the same
  key a second time. Call it outside any screen's own process.
  """
  @spec send_key(String.t(), String.t()) :: :ok | {:error, error()}
  def send_key(token, key),
    do: request(:post, "/api/v1/registrations/key", %{key: key}, token, @key_timeout) |> to_ok()

  @doc "Starts an email change: the service emails a code to the new address (CR-B6)."
  @spec change_email(String.t(), String.t()) :: :ok | {:error, error()}
  def change_email(token, email),
    do: request(:post, "/api/v1/registrations/email", %{email: email}, token) |> to_ok()

  @doc "Deletes the registration on the service (CR-B6, SV-06)."
  @spec delete(String.t()) :: :ok | {:error, error()}
  def delete(token), do: request(:delete, "/api/v1/registrations", nil, token) |> to_ok()

  defp to_ok({:ok, _}), do: :ok
  defp to_ok(error), do: error

  defp request(method, path, body, token, timeout \\ @timeout) do
    options =
      [
        method: method,
        base_url: Application.fetch_env!(:notepad, :registration_url),
        url: path,
        receive_timeout: timeout,
        connect_options: [timeout: 5_000],
        retry: false
      ]
      |> then(&if(body, do: Keyword.put(&1, :json, body), else: &1))
      |> then(&if(token, do: Keyword.put(&1, :auth, {:bearer, token}), else: &1))
      |> Keyword.merge(Application.get_env(:notepad, :registration_req_options, []))

    case Req.request(options) do
      {:ok, %Req.Response{status: status, body: body}} when status in 200..299 ->
        {:ok, if(is_map(body), do: body, else: %{})}

      {:ok, %Req.Response{} = response} ->
        {:error, error(response)}

      {:error, _exception} ->
        {:error, :offline}
    end
  end

  defp error(%Req.Response{status: 429} = response) do
    seconds =
      case Req.Response.get_header(response, "retry-after") do
        [value | _] -> String.to_integer(value)
        _ -> 60
      end

    {:rate_limited, seconds}
  rescue
    ArgumentError -> {:rate_limited, 60}
  end

  defp error(%Req.Response{body: %{"error" => code} = body}) do
    case code do
      "bad_token" -> :bad_token
      "not_found" -> :not_found
      "already_registered" -> :already_registered
      "code_expired" -> :code_expired
      "wrong_code" -> {:wrong_code, body["tries_left"] || 0}
      "invalid" -> :invalid
      _ -> :service_error
    end
  end

  defp error(_response), do: :service_error
end

defmodule Notepad.Registration.LogTest do
  @moduledoc """
  RT-08: the plain key and the token never reach a log, even at debug level,
  where Ecto logs every query with its parameters.
  """
  # Not async: the Logger level is global.
  use Notepad.DataCase

  @moduletag :capture_log

  import ExUnit.CaptureLog

  alias Notepad.{Registration, RegistrationStub, Repo}
  alias Notepad.Registration.Record

  setup do
    level = Logger.level()
    Logger.configure(level: :debug)
    on_exit(fn -> Logger.configure(level: level) end)
    %{service: RegistrationStub.start(), admin: admin_fixture(%{"username" => "boss"})}
  end

  test "registering, changing email, recovering and the outbox log no key or token", %{
    service: service,
    admin: admin
  } do
    form = %{"email" => "owner@example.com", "consent" => "true"}

    {keys, logged} =
      with_log([level: :debug], fn ->
        RegistrationStub.set(service, :key_offline, true)
        {:ok, _} = Registration.start(admin, form)
        {:ok, _, first} = Registration.verify(admin, RegistrationStub.code())

        {:ok, _} = Registration.change_email(admin, %{"email" => "new@example.com"})
        {:ok, _, second} = Registration.verify(admin, RegistrationStub.code())

        {:ok, found} = Registration.check_key(second)
        {:ok, _, third} = Registration.finish_recovery(found, %{"password" => "brand new pass 7"})

        RegistrationStub.set(service, :key_offline, false)
        :sent = Registration.flush_outbox()
        [first, second, third]
      end)

    # The capture worked: Ecto's queries on the table are in it.
    assert logged =~ ~s("registration")
    refute Registration.outbox?()
    token = Repo.one!(Record).token

    for secret <- [token | keys ++ Enum.map(keys, &String.replace(&1, "-", ""))] do
      refute logged =~ secret
    end
  end

  test "typed keys and codes are filtered from the request and LiveView logs" do
    params = %{
      "recovery" => %{"key" => "RK7Q-M2XD-94PL-TWEN-8HJC"},
      "verify" => %{"code" => "123456"},
      "user" => %{"password" => "brand new pass 7"},
      "_csrf_token" => "abc"
    }

    assert Phoenix.Logger.filter_values(params) == %{
             "recovery" => %{"key" => "[FILTERED]"},
             "verify" => %{"code" => "[FILTERED]"},
             "user" => %{"password" => "[FILTERED]"},
             "_csrf_token" => "[FILTERED]"
           }
  end
end

defmodule Notepad.Registration.OutboxTest do
  @moduledoc "CR-C4: a key whose email failed is emailed later by itself, with no sign-in."
  use Notepad.DataCase

  import ExUnit.CaptureLog

  alias Notepad.{Registration, RegistrationStub}
  alias Notepad.Registration.Outbox

  @form %{"email" => "owner@example.com", "business_name" => "", "consent" => "true"}

  setup do
    %{service: RegistrationStub.start(), admin: admin_fixture(%{"username" => "boss"})}
  end

  # Waits a full interval before its first try, so the test can let it use the
  # fake service first; each test then asks for a try with :retry.
  defp start_outbox do
    pid =
      start_supervised!(
        {Outbox, name: nil, enabled: true, first: :later, interval: :timer.hours(1)}
      )

    RegistrationStub.allow(pid)
    pid
  end

  defp try_now(pid) do
    send(pid, :retry)
    :sys.get_state(pid)
  end

  test "a key whose email failed is sent by itself once the service answers", %{
    service: service,
    admin: admin
  } do
    RegistrationStub.set(service, :key_offline, true)
    {:ok, _} = Registration.start(admin, @form)
    {:ok, _, key} = Registration.verify(admin, RegistrationStub.code())
    pid = start_outbox()

    log = capture_log(fn -> try_now(pid) end)
    assert Registration.outbox?()
    assert log =~ "will retry"
    refute log =~ key

    %{timer: timer} = :sys.get_state(pid)
    assert Process.read_timer(timer) > 0

    RegistrationStub.set(service, :key_offline, false)
    try_now(pid)
    refute Registration.outbox?()
    assert RegistrationStub.keys(service) == [key]
  end

  test "with no key waiting, the service is not called", %{service: service, admin: admin} do
    {:ok, _} = Registration.start(admin, @form)
    {:ok, _, nil} = Registration.verify(admin, RegistrationStub.code())
    calls = RegistrationStub.calls(service)

    try_now(start_outbox())
    assert RegistrationStub.calls(service) == calls
  end

  test "turned off, it does not run" do
    assert :ignore = Outbox.init(enabled: false)
  end
end

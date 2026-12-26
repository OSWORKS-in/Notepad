defmodule Notepad.Registration do
  @moduledoc """
  Registration and recovery keys (change request B and C).

  An Admin may register the install with the OSWORKS registration service:
  their email address is verified with a 6-digit code, and a recovery key is
  sent to it. If the registered Admin forgets their password, the key, typed on
  the sign-in screen, lets them choose a new one without OSWORKS support.

    * Registration is optional. Only Admins register, change the email or
      unregister (CR-B4); the registration belongs to the Admin who made it,
      and recovery recovers that Admin (CR-C6).
    * The key is never kept, only its hash (CR-C1). It is held in
      `outbox_key`, encrypted, while its email is owed because the service could
      not be reached, and dropped the moment the service takes it (CR-C4).
    * A wrong key counts like a wrong password, 5 tries then 15 minutes
      (CR-C5), under a lockout name no username can have.
    * Every network call is here, through `Notepad.Registration.Client`; the
      rest of the app never uses the network (CR-B7, RT-17).
  """

  import Ecto.Query
  require Logger
  alias Ecto.Multi
  alias Notepad.{Accounts, Audit, Authz, Repo, Setting}
  alias Notepad.Accounts.User
  alias Notepad.Registration.{Client, Key, Record}

  # Writes that carry the kept key or the token are kept out of Ecto's query
  # log, so not even a debug-level log holds them (RT-08).
  @quiet [log: false]

  @app "notepad"
  @lockout_name "#recovery-key"
  @reminder_days 30

  # How long a screen waits for the key's email before it shows the key. The
  # send itself goes on. Below LiveView's 30 seconds, after a 10 second call.
  @key_wait :timer.seconds(10)

  @type client_error :: Client.error()

  ## Reading

  @doc "The registration, pending or verified, or nil."
  @spec get() :: Record.t() | nil
  def get, do: Repo.one(from(r in Record, preload: :user, limit: 1))

  @doc "True when the install is registered (the email verified)."
  @spec registered?() :: boolean()
  def registered?, do: Repo.exists?(from(r in Record, where: r.status == "verified"))

  @doc """
  True when `user` is the Admin whose recovery key works: the install is
  registered and they registered it (CR-B4).
  """
  @spec key_holder?(Notepad.Accounts.User.t() | nil) :: boolean()
  def key_holder?(%{id: id, role: :admin}),
    do: Repo.exists?(from(r in Record, where: r.status == "verified" and r.user_id == ^id))

  def key_holder?(_user), do: false

  @doc """
  The id of that Admin, for screens that show many people and give this one a
  tick, or nil when there is none.
  """
  @spec key_holder_id() :: integer() | nil
  def key_holder_id do
    Repo.one(
      from(r in Record,
        join: u in assoc(r, :user),
        where: r.status == "verified" and u.role == :admin,
        select: u.id,
        limit: 1
      )
    )
  end

  @doc """
  The registered email for the sign-in screen, masked: `ra•••@g•••.com`
  (CR-C3). Nil when the install is not registered.
  """
  @spec masked_email() :: String.t() | nil
  def masked_email do
    case Repo.one(from(r in Record, where: r.status == "verified", select: r.email)) do
      nil -> nil
      email -> mask(email)
    end
  end

  @doc """
  Hides most of an email address: the first two letters of the name, the first
  letter of the domain and its last part.

      iex> Notepad.Registration.mask("arjun.kumar@example.co.in")
      "ar•••@e•••.in"
      iex> Notepad.Registration.mask("a@localhost")
      "a•••@l•••"
      iex> Notepad.Registration.mask("not an address")
      "•••"
  """
  @spec mask(String.t()) :: String.t()
  def mask(email) do
    case String.split(email, "@", parts: 2) do
      [local, domain] when local != "" and domain != "" ->
        String.slice(local, 0, 2) <> "•••@" <> mask_domain(domain)

      _ ->
        "•••"
    end
  end

  defp mask_domain(domain) do
    first = String.first(domain)

    case domain |> String.split(".") |> Enum.reject(&(&1 == "")) do
      [_, _ | _] = parts -> first <> "•••." <> List.last(parts)
      _ -> first <> "•••"
    end
  end

  @doc "This install's id for the service: random, made once, kept in settings."
  @spec install_id() :: String.t()
  def install_id do
    case Repo.get(Setting, "install_id") do
      %Setting{value: id} ->
        id

      nil ->
        Repo.insert!(
          %Setting{key: "install_id", value: Ecto.UUID.generate()},
          on_conflict: :nothing,
          conflict_target: :key
        )

        Repo.get!(Setting, "install_id").value
    end
  end

  ## Reminder banner (CR-B5)

  @doc """
  True when `user` should see the reminder to register: an Admin of an install
  that is not registered, who has not hidden it in the last 30 days.
  """
  @spec reminder?(User.t() | nil) :: boolean()
  def reminder?(user) do
    Authz.admin?(user) and not registered?() and not reminder_hidden?(user)
  end

  defp reminder_hidden?(user) do
    case Repo.get(Setting, reminder_key(user)) do
      %Setting{value: value} ->
        case DateTime.from_iso8601(value) do
          {:ok, until, _} -> DateTime.compare(until, DateTime.utc_now()) == :gt
          _ -> false
        end

      nil ->
        false
    end
  end

  @doc "Hides the reminder from `user` for 30 days."
  @spec hide_reminder(User.t()) :: :ok
  def hide_reminder(%User{} = user) do
    until = DateTime.utc_now() |> DateTime.add(@reminder_days, :day) |> DateTime.to_iso8601()

    Repo.insert!(%Setting{key: reminder_key(user), value: until},
      on_conflict: [set: [value: until, updated_at: DateTime.utc_now()]],
      conflict_target: :key
    )

    :ok
  end

  defp reminder_key(%{id: id}), do: "registration_reminder_hidden:#{id}"

  ## Registering (CR-B1 to CR-B4)

  @doc "A changeset for the Register form."
  @spec change_form(map()) :: Ecto.Changeset.t()
  def change_form(attrs \\ %{}), do: Record.form_changeset(attrs)

  @doc "A changeset for the Change email form."
  @spec change_email_form(map()) :: Ecto.Changeset.t()
  def change_email_form(attrs \\ %{}), do: Record.email_changeset(attrs)

  @doc """
  Sends the email address (and business name) to the service, which emails a
  code (CR-B2, CR-B3). The registration is pending until `verify/2`.
  """
  @spec start(User.t(), map()) ::
          {:ok, Record.t()}
          | {:error, Ecto.Changeset.t() | :forbidden | :already_registered | client_error()}
  def start(actor, attrs) do
    with :ok <- Authz.authorize(actor, :manage_registration),
         {:ok, form} <- Ecto.Changeset.apply_action(Record.form_changeset(attrs), :insert),
         :ok <- if(registered?(), do: {:error, :already_registered}, else: :ok) do
      now = DateTime.utc_now()
      business = blank_to_nil(form[:business_name])

      body = %{
        install_id: install_id(),
        app: @app,
        app_version: app_version(),
        email: form.email,
        business_name: business,
        consent_at: now
      }

      with :ok <- Client.start(body) do
        Repo.delete_all(Record)

        record =
          Repo.insert!(%Record{
            user_id: actor.id,
            status: "pending",
            email: form.email,
            business_name: business,
            consent_at: now
          })

        {:ok, record}
      end
    end
  end

  @doc "Asks the service for a new code: for a pending registration or email change."
  @spec resend_code(User.t()) :: :ok | {:error, :forbidden | :not_found | client_error()}
  def resend_code(actor) do
    with :ok <- Authz.authorize(actor, :manage_registration) do
      case get() do
        %Record{status: "pending"} = record ->
          Client.start(%{
            install_id: install_id(),
            app: @app,
            app_version: app_version(),
            email: record.email,
            business_name: record.business_name,
            consent_at: record.consent_at
          })

        %Record{status: "verified", pending_email: email, token: token} when is_binary(email) ->
          Client.change_email(token, email)

        _ ->
          {:error, :not_found}
      end
    end
  end

  @doc """
  Checks the code for a pending registration or a pending email change.

  On success a new recovery key is made, its hash kept, and the key emailed
  (CR-C1). The result carries the key only when its email could not be sent,
  so the screen shows it once (CR-C4); otherwise `nil`.
  """
  @spec verify(User.t(), String.t()) ::
          {:ok, Record.t(), String.t() | nil}
          | {:error, :forbidden | :not_found | client_error()}
  def verify(actor, code) do
    code = code |> to_string() |> String.replace(~r/\D/, "")

    with :ok <- Authz.authorize(actor, :manage_registration) do
      case get() do
        %Record{status: "pending"} = record ->
          verify_registration(actor, record, code)

        %Record{pending_email: email} = record when is_binary(email) ->
          verify_email(actor, record, code)

        _ ->
          {:error, :not_found}
      end
    end
  end

  defp verify_registration(actor, record, code) do
    with {:ok, token} <- Client.verify(install_id(), code, nil) |> token_only() do
      key = Key.generate()

      {:ok, %{record: record}} =
        Multi.new()
        |> Multi.update(
          :record,
          Ecto.Changeset.change(record,
            status: "verified",
            token: token,
            key_hash: Key.hash(key),
            outbox_key: Key.seal(key),
            registered_at: DateTime.utc_now()
          ),
          @quiet
        )
        |> Audit.log_multi(:log, actor, "registration_completed", fn _ ->
          [details: %{"email" => mask(record.email)}]
        end)
        |> Repo.transaction()

      {:ok, record, send_or_hold(key)}
    end
  end

  defp verify_email(actor, record, code) do
    with :ok <- Client.verify(install_id(), code, record.token) |> ok_only() do
      key = Key.generate()
      old = record.email

      {:ok, %{record: record}} =
        Multi.new()
        |> Multi.update(
          :record,
          Ecto.Changeset.change(record,
            email: record.pending_email,
            pending_email: nil,
            key_hash: Key.hash(key),
            outbox_key: Key.seal(key)
          ),
          @quiet
        )
        |> Audit.log_multi(:log, actor, "registration_email_changed", fn %{record: new} ->
          [details: %{"email" => %{"old" => mask(old), "new" => mask(new.email)}}]
        end)
        |> Repo.transaction()

      {:ok, record, send_or_hold(key)}
    end
  end

  defp ok_only({:ok, _token}), do: :ok
  defp ok_only(other), do: other

  # A first verification must hand over the token (SV-03).
  defp token_only(:ok), do: {:error, :service_error}
  defp token_only(other), do: other

  @doc "Starts an email change: the service sends a code to the new address (CR-B6)."
  @spec change_email(User.t(), map()) ::
          {:ok, Record.t()}
          | {:error, Ecto.Changeset.t() | :forbidden | :not_found | client_error()}
  def change_email(actor, attrs) do
    with :ok <- Authz.authorize(actor, :manage_registration),
         %Record{status: "verified"} = record <- get() || {:error, :not_found},
         {:ok, form} <- Ecto.Changeset.apply_action(Record.email_changeset(attrs), :update),
         :ok <- Client.change_email(record.token, form.email) do
      {:ok, record |> Ecto.Changeset.change(pending_email: form.email) |> Repo.update!()}
    else
      %Record{} -> {:error, :not_found}
      error -> error
    end
  end

  @doc """
  Stops a pending registration or email change. Nothing is sent: the service
  drops an unused code by itself after 10 minutes.
  """
  @spec cancel_pending(User.t()) :: :ok | {:error, :forbidden}
  def cancel_pending(actor) do
    with :ok <- Authz.authorize(actor, :manage_registration) do
      case get() do
        %Record{status: "pending"} = record ->
          Repo.delete!(record)

        %Record{pending_email: e} = record when is_binary(e) ->
          record |> Ecto.Changeset.change(pending_email: nil) |> Repo.update!()

        _ ->
          nil
      end

      :ok
    end
  end

  @doc """
  Deletes the registration on the service and here; the key stops working
  (CR-B6). Needs the service: offline, nothing changes.
  """
  @spec unregister(User.t()) :: :ok | {:error, :forbidden | :not_found | client_error()}
  def unregister(actor) do
    with :ok <- Authz.authorize(actor, :manage_registration),
         %Record{status: "verified"} = record <- get() || {:error, :not_found},
         :ok <- deleted_on_service(Client.delete(record.token)) do
      {:ok, _} =
        Multi.new()
        |> Multi.delete(:record, record)
        |> Audit.log_multi(:log, actor, "registration_removed", fn _ ->
          [details: %{"email" => mask(record.email)}]
        end)
        |> Repo.transaction()

      :ok
    else
      %Record{} -> {:error, :not_found}
      error -> error
    end
  end

  # Already gone on the service (deleted by support, SV-06) counts as done. The
  # service checks the token first, so that answer is `bad_token`.
  defp deleted_on_service({:error, reason}) when reason in [:bad_token, :not_found], do: :ok
  defp deleted_on_service(result), do: result

  ## Restoring a backup (FR-17)

  # A backup does not hold the registration: it belongs to this computer. While
  # a restore replaces the users, the registration waits outside the database,
  # inside the restore's transaction, because it points at one of them.

  @doc "Takes the registration out, for `put_back/1`. Call it in a transaction."
  @spec take_out() :: Record.t() | nil
  def take_out do
    record = get()
    if record, do: Repo.delete!(record)
    record
  end

  @doc """
  Puts the registration back after the users were replaced, if the Admin who
  registered is among them. The same number is not enough, because in a backup
  from another computer it can be another person: the username and the moment
  the account was made must match too. Otherwise the registration ends here, so
  that a recovery key never opens somebody else's account.
  """
  @spec put_back(Record.t() | nil) :: :none | :kept | {:removed, Record.t()}
  def put_back(nil), do: :none

  def put_back(%Record{user: owner} = record) do
    case Repo.get(User, owner.id) do
      %User{role: :admin, username: name, inserted_at: made}
      when name == owner.username and made == owner.inserted_at ->
        row = Map.take(record, Record.__schema__(:fields))
        {1, _} = Repo.insert_all(Record, [row], @quiet)
        :kept

      _ ->
        # The service knows this install by its id and keeps the old
        # registration until it is told; with a new id, registering again works
        # even when that call never gets through.
        Repo.delete_all(from(s in Setting, where: s.key == "install_id"))
        {:removed, record}
    end
  end

  @doc """
  Finishes `put_back/1` once the restore is saved: a registration that ended is
  logged, and deleted on the service too when it can be reached.
  """
  @spec after_restore(User.t(), :none | :kept | {:removed, Record.t()}) ::
          :none | :kept | :removed
  def after_restore(actor, {:removed, record}) do
    Audit.log(actor, "registration_removed", details: %{"email" => mask(record.email)})

    if record.token do
      Task.Supervisor.start_child(Notepad.TaskSupervisor, fn -> Client.delete(record.token) end)
    end

    :removed
  end

  def after_restore(_actor, result), do: result

  ## Recovery (CR-C3 to CR-C6), signed out

  @doc """
  Checks a recovery key typed on the sign-in screen.

  Returns the registered Admin, or `{:error, :invalid}`, `{:error, {:locked,
  until}}` or `{:error, :not_registered}`. Nothing changes until
  `finish_recovery/2`. Every wrong try is logged as `recovery_key_failed`.
  """
  @spec check_key(term()) ::
          {:ok, User.t()} | {:error, :invalid | :not_registered | {:locked, DateTime.t()}}
  def check_key(typed) do
    now = DateTime.utc_now()

    case Repo.one(from(r in Record, where: r.status == "verified", preload: :user)) do
      nil ->
        {:error, :not_registered}

      record ->
        case Accounts.lock_status(@lockout_name, now) do
          {:locked, until} ->
            log_failed(record.user, "locked")
            {:error, {:locked, until}}

          :ok ->
            if Key.matches?(typed, record.key_hash) do
              Accounts.clear_failures(@lockout_name)
              {:ok, record.user}
            else
              result =
                Accounts.record_failure(@lockout_name, now,
                  seconds: Application.fetch_env!(:notepad, :recovery_lockout_seconds)
                )

              log_failed(
                record.user,
                if(match?({:error, {:locked, _}}, result), do: "now locked", else: "wrong key")
              )

              result
            end
        end
    end
  end

  defp log_failed(user, reason) do
    Audit.log(user, "recovery_key_failed", details: %{"reason" => reason})
  end

  @doc """
  Sets the registered Admin's new password after `check_key/1` (CR-C3).

  The account is reactivated if it was switched off (CR-C6), its sessions end,
  the used key stops working and a new one is made (CR-C4). Logged as
  `recovery_key_used`. The result carries the new key only when its email
  could not be sent, to be shown once; otherwise `nil`.
  """
  @spec finish_recovery(User.t(), map()) ::
          {:ok, User.t(), String.t() | nil} | {:error, :not_registered | Ecto.Changeset.t()}
  def finish_recovery(%User{id: user_id}, attrs) do
    attrs = Map.take(attrs, ["password", "password_confirmation"])
    user = Repo.get!(User, user_id)
    key = Key.generate()

    Multi.new()
    |> Multi.run(:record, fn repo, _ ->
      case repo.one(from(r in Record, where: r.status == "verified" and r.user_id == ^user_id)) do
        nil -> {:error, :not_registered}
        record -> {:ok, record}
      end
    end)
    |> Multi.update(:user, fn _ ->
      user
      |> User.password_changeset(attrs)
      |> Ecto.Changeset.change(
        active: true,
        must_change_password: false,
        temporary_password_until: nil
      )
    end)
    |> Multi.update(
      :key,
      fn %{record: record} ->
        Ecto.Changeset.change(record, key_hash: Key.hash(key), outbox_key: Key.seal(key))
      end,
      @quiet
    )
    |> Audit.log_multi(:log, user, "recovery_key_used", fn %{user: new} ->
      [details: if(user.active, do: %{}, else: %{"reactivated" => new.active})]
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{user: user}} ->
        Accounts.sign_out_user(user.id)
        Accounts.unlock_everywhere(user)
        {:ok, user, send_or_hold(key)}

      {:error, :record, reason, _} ->
        {:error, reason}

      {:error, :user, changeset, _} ->
        {:error, %{changeset | action: :update}}
    end
  end

  @doc """
  Makes a new recovery key for the registered Admin and emails it, for when the
  key's email never came or was lost. The old key stops working at once. Only
  the Admin the key recovers may ask, because a key that cannot be emailed is
  shown on their screen. Logged as `recovery_key_sent`. The result carries the
  new key only when its email could not be sent, to be shown once.
  """
  @spec send_new_key(User.t()) :: {:ok, String.t() | nil} | {:error, :forbidden}
  def send_new_key(%User{} = actor) do
    with :ok <- Authz.authorize(actor, :manage_registration),
         true <- key_holder?(actor) || {:error, :forbidden} do
      key = Key.generate()

      {:ok, _} =
        Multi.new()
        |> Multi.update_all(
          :key,
          from(r in Record, where: r.status == "verified" and r.user_id == ^actor.id),
          [set: [key_hash: Key.hash(key), outbox_key: Key.seal(key)]],
          @quiet
        )
        |> Audit.log_multi(:log, actor, "recovery_key_sent", fn _ -> [] end)
        |> Repo.transaction()

      {:ok, send_or_hold(key)}
    end
  end

  @doc "A changeset for the recovery new-password form."
  @spec change_password(map()) :: Ecto.Changeset.t()
  def change_password(attrs \\ %{}), do: Accounts.change_password(attrs)

  ## The key's email (CR-C4)

  @doc "True when a recovery key is still waiting for its email."
  @spec outbox?() :: boolean()
  def outbox?, do: Repo.exists?(from(r in Record, where: not is_nil(r.outbox_key)))

  @doc """
  Sends a key that is waiting for its email, and forgets it once the service
  has it, or once the service says the registration is gone. Runs when the app
  starts, every 5 minutes while it is open (`Notepad.Registration.Outbox`), and
  when an Admin signs in.

  Only one send runs at a time, so a key is not emailed twice: a second caller
  waits, looks again, and finds nothing left to send. The email can take up to
  2 minutes.
  """
  @spec flush_outbox() :: :sent | :nothing | {:error, client_error()}
  def flush_outbox, do: :global.trans({{__MODULE__, :outbox}, self()}, &send_held/0, [node()])

  # The key is read here, inside the lock: before it, another send may still be
  # about to finish.
  defp send_held do
    case Repo.one(from(r in Record, where: r.status == "verified" and not is_nil(r.outbox_key))) do
      nil ->
        :nothing

      %Record{id: id, token: token, outbox_key: kept} ->
        case Key.unseal(kept) do
          {:ok, key} ->
            send_key(id, token, kept, key)

          # Encrypted with another secret, so it can't be read any more. The
          # Admin can send a new key from Account.
          :error ->
            Logger.warning("a recovery key waiting for its email could not be read; dropped")
            drop_outbox(id, kept)
            :nothing
        end
    end
  end

  defp send_key(id, token, kept, key) do
    case Client.send_key(token, key) do
      :ok ->
        drop_outbox(id, kept)
        :sent

      # The service no longer has this registration (support deleted it): the
      # email can never be sent, so the key, already shown once, is not kept.
      {:error, reason} = error when reason in [:bad_token, :not_found] ->
        drop_outbox(id, kept)
        error

      error ->
        error
    end
  end

  defp drop_outbox(id, kept) do
    Repo.update_all(
      from(r in Record, where: r.id == ^id and r.outbox_key == ^kept),
      [set: [outbox_key: nil]],
      @quiet
    )
  end

  # After a new key is stored: email it now if possible, else return it so the
  # screen can show it once. A slow email is not given up: the same send goes on
  # in the background after the screen stops waiting for it.
  defp send_or_hold(key) do
    task = Task.Supervisor.async_nolink(Notepad.TaskSupervisor, &flush_outbox/0)

    case Task.yield(task, Application.get_env(:notepad, :registration_key_wait, @key_wait)) do
      {:ok, done} when done in [:sent, :nothing] ->
        nil

      nil ->
        Task.ignore(task)
        key

      _failed ->
        key
    end
  end

  defp app_version, do: :notepad |> Application.spec(:vsn) |> to_string()

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(value), do: if(String.trim(value) == "", do: nil, else: value)
end

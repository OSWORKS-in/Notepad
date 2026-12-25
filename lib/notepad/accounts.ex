defmodule Notepad.Accounts do
  @moduledoc """
  Users, signing in and sessions (FR-01 to FR-05).

    * There are no built-in users or passwords. On first launch the person
      setting up creates the Admin with `create_first_admin/1` (FR-01, NFR-09).
    * Passwords are hashed with bcrypt (FR-02).
    * After 5 failed attempts a username is locked for 5 minutes (FR-03), for
      the computer login that made them, so another computer login cannot lock
      it. The counter is kept for unknown usernames too, so it reveals nothing.
    * Sessions expire after 15 minutes without activity (FR-04).
    * An Admin can create users, deactivate them and reset their passwords;
      deactivated users cannot sign in and are signed out at once (FR-05).
    * A reset or a new user gets a temporary password made by the app, which
      the Admin reads out once and never types. It signs in once within 7
      days; the user must then choose their own before anything else
      (change request CR-A1 to CR-A7).
    * `recover_admin/2` is the support recovery tool's way back in when no
      Admin can sign in (CR-D1 to CR-D3).
  """

  import Ecto.Query
  alias Ecto.Multi
  alias Notepad.{Audit, Authz, Drives, Notes, Repo}
  alias Notepad.Accounts.{LoginAttempt, Photo, Session, TempPassword, User}

  @temporary_days 7

  ## First run

  @doc "True until the first Admin has been created."
  @spec first_run?() :: boolean()
  def first_run?, do: not Repo.exists?(User)

  @doc """
  Creates the first Admin. Refused with `{:error, :already_set_up}` once any
  user exists; the check and the insert run in one transaction.
  """
  @spec create_first_admin(map()) ::
          {:ok, User.t()} | {:error, :already_set_up} | {:error, Ecto.Changeset.t()}
  def create_first_admin(attrs) do
    attrs = attrs |> stringify() |> Map.put("role", "admin")

    Multi.new()
    |> Multi.run(:first_run, fn repo, _ ->
      if repo.exists?(User), do: {:error, :already_set_up}, else: {:ok, true}
    end)
    |> Multi.insert(:user, User.create_changeset(%User{}, attrs))
    |> Audit.log_multi(:log, :system, "setup", fn %{user: user} ->
      [details: %{"admin" => user.username}]
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{user: user}} -> {:ok, user}
      {:error, :first_run, reason, _} -> {:error, reason}
      {:error, :user, changeset, _} -> {:error, changeset}
    end
  end

  ## Signing in

  @doc """
  Checks a username and password.

  Returns `{:ok, user}`, `{:error, :invalid}`, `{:error, :inactive}` (right
  password, deactivated account), `{:error, :temporary_expired}` (a temporary
  password already used or past its 7 days) or `{:error, {:locked, until}}`.
  Every outcome is written to the activity log.

  A temporary password is used up by signing in with it: the user is then held
  on "Choose your password" (`NotepadWeb.UserAuth`), and the same password does
  not sign in again. It may be typed in lower case.
  """
  @spec authenticate(term(), term()) ::
          {:ok, User.t()}
          | {:error, :invalid | :inactive | :temporary_expired | {:locked, DateTime.t()}}
  def authenticate(username, password) do
    # No username starts with "#": the other lockout counters do.
    username =
      username |> User.normalize_username() |> String.trim_leading("#") |> String.slice(0, 64)

    password = if is_binary(password), do: password, else: ""
    now = DateTime.utc_now()

    case lock_status(username, now) do
      {:locked, until} ->
        log_failure(username, nil, "locked")
        {:error, {:locked, until}}

      :ok ->
        user = Repo.get_by(User, username: username)
        check_password(user, username, password, now)
    end
  end

  defp check_password(%User{} = user, username, password, now) do
    cond do
      not password_matches?(user, password) ->
        failed(username, user, now)

      not user.active ->
        log_failure(username, user, "deactivated")
        {:error, :inactive}

      user.must_change_password ->
        clear_failures(username)
        use_up_temporary(user, username, now)

      true ->
        clear_failures(username)
        Audit.log(user, "sign_in")
        {:ok, user}
    end
  end

  defp check_password(nil, username, _password, now) do
    # Spend the same time as a real check so timing does not reveal unknown names.
    Bcrypt.no_user_verify()
    failed(username, nil, now)
  end

  # A temporary password is shown in capitals, but may be typed in any case.
  defp password_matches?(user, password) do
    Bcrypt.verify_pass(password, user.hashed_password) or
      (user.must_change_password and String.upcase(password) != password and
         Bcrypt.verify_pass(String.upcase(password), user.hashed_password))
  end

  # Marks the temporary password used, in one statement, so two sign-ins at the
  # same moment cannot both get in with it.
  defp use_up_temporary(user, username, now) do
    query =
      from(u in User,
        where: u.id == ^user.id and u.must_change_password and u.temporary_password_until > ^now
      )

    case Repo.update_all(query, set: [temporary_password_until: now]) do
      {1, _} ->
        Audit.log(user, "sign_in", details: %{"password" => "temporary"})
        {:ok, %{user | temporary_password_until: now}}

      _ ->
        log_failure(username, user, "temporary password used or expired")
        {:error, :temporary_expired}
    end
  end

  defp failed(username, user, now) do
    result = record_failure(username, now)

    log_failure(
      username,
      user,
      if(match?({:error, {:locked, _}}, result), do: "now locked", else: "wrong password")
    )

    result
  end

  defp log_failure(username, user, reason) do
    Audit.log(%{id: user && user.id, username: username}, "sign_in_failed",
      details: %{"reason" => reason}
    )
  end

  @doc false
  # The lockout counter is shared with recovery keys (`Notepad.Registration`) and
  # the Change password form, which count under names no username can have.
  @spec lock_status(String.t(), DateTime.t()) :: :ok | {:locked, DateTime.t()}
  def lock_status(username, now) do
    case Repo.get_by(LoginAttempt, username: username, os_user: os_user()) do
      %LoginAttempt{locked_until: %DateTime{} = until} = attempt ->
        if DateTime.compare(until, now) == :gt do
          {:locked, until}
        else
          attempt |> Ecto.Changeset.change(locked_until: nil, failed_count: 0) |> Repo.update!()
          :ok
        end

      _ ->
        :ok
    end
  end

  @doc false
  @spec record_failure(String.t(), DateTime.t(), keyword()) ::
          {:error, :invalid | {:locked, DateTime.t()}}
  def record_failure(username, now, opts \\ []) do
    max = Application.fetch_env!(:notepad, :lockout_max_failures)
    seconds = opts[:seconds] || Application.fetch_env!(:notepad, :lockout_seconds)
    os_user = os_user()
    mine = from(a in LoginAttempt, where: a.username == ^username and a.os_user == ^os_user)

    delete_old_attempts(now)

    Repo.insert!(
      %LoginAttempt{username: username, os_user: os_user, failed_count: 0, updated_at: now},
      on_conflict: :nothing,
      conflict_target: [:username, :os_user]
    )

    # Atomic increment, so concurrent attempts are all counted.
    {1, [count]} =
      Repo.update_all(from(a in mine, select: a.failed_count),
        inc: [failed_count: 1],
        set: [updated_at: now]
      )

    if count >= max do
      until = DateTime.add(now, seconds, :second)

      Repo.update_all(mine, set: [locked_until: until, failed_count: 0])
      {:error, {:locked, until}}
    else
      {:error, :invalid}
    end
  end

  # Names are typed freely, so the counters would grow for ever.
  defp delete_old_attempts(now) do
    day_ago = DateTime.add(now, -24 * 60 * 60, :second)

    Repo.delete_all(
      from(a in LoginAttempt,
        where: a.updated_at < ^day_ago and (is_nil(a.locked_until) or a.locked_until < ^now)
      )
    )
  end

  @doc false
  # After a success: only what this computer login typed wrong.
  @spec clear_failures(String.t()) :: :ok
  def clear_failures(username) do
    os_user = os_user()

    Repo.delete_all(
      from(a in LoginAttempt, where: a.username == ^username and a.os_user == ^os_user)
    )

    :ok
  end

  @doc false
  # After a reset or a recovery: the name works again from every computer login.
  @spec unlock_everywhere(User.t()) :: :ok
  def unlock_everywhere(%User{} = user) do
    names = [user.username, password_form_name(user)]
    Repo.delete_all(from(a in LoginAttempt, where: a.username in ^names))
    :ok
  end

  defp os_user, do: to_string(Drives.os_user())
  defp password_form_name(%{id: id}), do: "#password:#{id}"

  ## Sessions

  @doc "Starts a session for `user` and returns the token for the session cookie."
  @spec create_session(User.t()) :: binary()
  def create_session(%User{id: user_id}) do
    token = :crypto.strong_rand_bytes(32)
    now = DateTime.utc_now()
    Repo.insert!(%Session{user_id: user_id, token_hash: hash(token), last_seen_at: now})
    token
  end

  @doc """
  Returns the user of a session token if the session exists, has been used in
  the last 15 minutes and belongs to an active user. An expired session is
  deleted. With `touch: true` the session's last activity time is updated.
  """
  @spec session_user(binary() | nil, keyword()) ::
          {:ok, User.t()} | {:error, :invalid | :expired}
  def session_user(token, opts \\ [])

  def session_user(token, opts) when is_binary(token) do
    now = DateTime.utc_now()

    query =
      from s in Session,
        join: u in assoc(s, :user),
        where: s.token_hash == ^hash(token),
        select: {s, u}

    case Repo.one(query) do
      nil ->
        {:error, :invalid}

      {session, user} ->
        cond do
          idle?(session, now) ->
            # Only the check that removes the session logs it, so a window and
            # its timer checking at the same moment do not log it twice.
            case Repo.delete_all(from(s in Session, where: s.id == ^session.id)) do
              {1, _} -> Audit.log(user, "sign_out", details: %{"reason" => "idle"})
              _ -> :ok
            end

            {:error, :expired}

          not user.active ->
            {:error, :invalid}

          true ->
            if opts[:touch], do: touch(session, now)
            {:ok, user}
        end
    end
  end

  def session_user(_token, _opts), do: {:error, :invalid}

  defp idle?(session, now) do
    DateTime.diff(now, session.last_seen_at, :second) >= idle_timeout_seconds()
  end

  # Updates at most every 20 seconds, to avoid a write on every click.
  defp touch(session, now) do
    if DateTime.diff(now, session.last_seen_at, :second) >= 20 do
      Repo.update_all(from(s in Session, where: s.id == ^session.id), set: [last_seen_at: now])
    end
  end

  @doc "Idle time after which a session ends (FR-04), in seconds."
  @spec idle_timeout_seconds() :: pos_integer()
  def idle_timeout_seconds, do: Application.fetch_env!(:notepad, :idle_timeout_seconds)

  @doc "Ends a session (sign out)."
  @spec delete_session(binary() | nil) :: :ok
  def delete_session(token) when is_binary(token) do
    Repo.delete_all(from(s in Session, where: s.token_hash == ^hash(token)))
    disconnect([hash(token)])
  end

  def delete_session(_), do: :ok

  @doc """
  Returns a function that closes the open screens of every current session.
  Used by restore: collect first, restore (which deletes all sessions), then
  call the function. `delay_ms` lets the screen that ran the restore move to the
  sign-in page before it is closed.
  """
  @spec prepare_sign_out_everyone(non_neg_integer()) :: (-> :ok)
  def prepare_sign_out_everyone(delay_ms \\ 1_500) do
    hashes = Repo.all(from(s in Session, select: s.token_hash))

    fn ->
      Repo.delete_all(Session)

      Task.start(fn ->
        Process.sleep(delay_ms)
        disconnect(hashes)
      end)

      :ok
    end
  end

  @doc """
  Ends every session of a user and closes their open screens at once (a reset,
  a deactivation, a recovery, a password change). `keep: token` leaves that one
  session signed in.
  """
  @spec sign_out_user(integer(), keyword()) :: :ok
  def sign_out_user(user_id, opts \\ []) do
    sessions = from(s in Session, where: s.user_id == ^user_id, select: s.token_hash)

    sessions =
      case opts[:keep] do
        token when is_binary(token) -> from(s in sessions, where: s.token_hash != ^hash(token))
        _ -> sessions
      end

    {_, hashes} = Repo.delete_all(sessions)
    disconnect(hashes)
  end

  @doc """
  The topic for a session's live connections. Broadcasting `"disconnect"` on it
  closes the session's open screens at once.
  """
  @spec live_socket_id(binary()) :: String.t()
  def live_socket_id(token), do: topic(hash(token))

  defp topic(token_hash), do: "user_session:" <> Base.url_encode64(token_hash, padding: false)

  defp disconnect(hashes) do
    for h <- hashes do
      Phoenix.PubSub.broadcast(Notepad.PubSub, topic(h), %Phoenix.Socket.Broadcast{
        topic: topic(h),
        event: "disconnect",
        payload: %{}
      })
    end

    :ok
  end

  defp hash(token), do: :crypto.hash(:sha256, token)

  ## Administration (Admin only)

  @doc "Lists all users, by username."
  @spec list_users(User.t()) :: {:ok, [User.t()]} | {:error, :forbidden}
  def list_users(actor) do
    with :ok <- Authz.authorize(actor, :manage_users) do
      {:ok, Repo.all(from(u in User, order_by: u.username))}
    end
  end

  @doc "Returns a changeset for the first-run setup form (username and password)."
  @spec change_new_user(map()) :: Ecto.Changeset.t()
  def change_new_user(attrs \\ %{}), do: User.create_changeset(%User{}, attrs, hash: false)

  @doc "Returns a changeset for the Admin's Add user form (username and role)."
  @spec change_added_user(map()) :: Ecto.Changeset.t()
  def change_added_user(attrs \\ %{}), do: User.new_user_changeset(%User{}, attrs)

  @doc "How long a temporary password works, in days (CR-A2)."
  @spec temporary_days() :: pos_integer()
  def temporary_days, do: @temporary_days

  @doc """
  Creates a user with role `\"user\"` or `\"admin\"` and a temporary password
  (CR-A5). Returns the password once, to show to the Admin; it is not kept.
  """
  @spec create_user(User.t(), map()) ::
          {:ok, User.t(), String.t()} | {:error, :forbidden} | {:error, Ecto.Changeset.t()}
  def create_user(actor, attrs) do
    with :ok <- Authz.authorize(actor, :manage_users) do
      {temp, until} = new_temporary()

      Multi.new()
      |> Multi.insert(:user, fn _ ->
        %User{}
        |> User.new_user_changeset(stringify(attrs))
        |> User.temporary_password_changeset(temp, until)
      end)
      |> Audit.log_multi(:log, actor, "user_create", fn %{user: u} ->
        [details: %{"username" => u.username, "role" => to_string(u.role)}]
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{user: user}} -> {:ok, user, temp}
        {:error, :user, changeset, _} -> {:error, changeset}
      end
    end
  end

  defp new_temporary do
    until = DateTime.add(DateTime.utc_now(), @temporary_days * 24 * 60 * 60, :second)
    {TempPassword.generate(), until}
  end

  @doc """
  Activates or deactivates a user. A deactivated user's sessions end at once.

  An Admin cannot deactivate themselves, and must still be an active Admin at the
  moment of the change, so one active Admin always remains: two Admins who switch
  each other off at the same time cannot both succeed.
  """
  @spec set_active(User.t(), integer(), boolean()) ::
          {:ok, User.t()} | {:error, :forbidden | :not_found | :self}
  def set_active(actor, user_id, active?) when is_boolean(active?) do
    with :ok <- Authz.authorize(actor, :manage_users),
         :ok <- if(user_id == actor.id and not active?, do: {:error, :self}, else: :ok) do
      action = if active?, do: "user_activate", else: "user_deactivate"

      Multi.new()
      |> Multi.run(:actor, fn repo, _ -> still_admin(repo, actor) end)
      |> Multi.run(:found, fn repo, _ ->
        case repo.get(User, user_id) do
          nil -> {:error, :not_found}
          user -> {:ok, user}
        end
      end)
      |> Multi.update(:user, fn %{found: user} -> Ecto.Changeset.change(user, active: active?) end)
      |> Audit.log_multi(:log, actor, action, fn %{user: user} ->
        [details: %{"username" => user.username}]
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{user: user}} ->
          unless active?, do: sign_out_user(user.id)
          {:ok, user}

        {:error, step, reason, _} when step in [:actor, :found] ->
          {:error, reason}
      end
    end
  end

  # Reads every active Admin, and holds those rows until the change is saved.
  defp still_admin(repo, actor) do
    admins =
      from(u in User, where: u.role == :admin and u.active, order_by: u.id)
      |> Repo.for_update()
      |> repo.all()

    case Enum.find(admins, &(&1.id == actor.id)) do
      nil -> {:error, :forbidden}
      admin -> {:ok, admin}
    end
  end

  @doc """
  Gives another user a temporary password (CR-A1) and ends their sessions
  (CR-A7). Returns the password once, to show to the Admin; it is not kept, and
  the log records only who reset whom. Admins change their own password under
  Account instead (`{:error, :self}`).
  """
  @spec reset_password(User.t(), integer()) ::
          {:ok, User.t(), String.t()} | {:error, :forbidden | :not_found | :self}
  def reset_password(actor, user_id) do
    with :ok <- Authz.authorize(actor, :manage_users),
         %User{} = user <- Repo.get(User, user_id) || {:error, :not_found},
         :ok <- if(user.id == actor.id, do: {:error, :self}, else: :ok) do
      {temp, until} = new_temporary()

      {:ok, %{user: user}} =
        Multi.new()
        |> Multi.update(:user, User.temporary_password_changeset(user, temp, until))
        |> Audit.log_multi(:log, actor, "password_reset", fn _ ->
          [details: %{"username" => user.username, "temporary" => true}]
        end)
        |> Repo.transaction()

      sign_out_user(user.id)
      unlock_everywhere(user)
      {:ok, user, temp}
    end
  end

  @doc """
  Sets the password of a user who signed in with a temporary one (CR-A3, CR-A4).
  The new password must differ from the temporary one; the usual rules apply.
  Logged as `password_set`, with no password (CR-A6).
  """
  @spec set_password_after_reset(User.t(), map()) ::
          {:ok, User.t()} | {:error, :forbidden} | {:error, Ecto.Changeset.t()}
  def set_password_after_reset(actor, attrs) do
    attrs = stringify(attrs)

    with :ok <- Authz.authorize(actor, :change_own_password),
         %User{must_change_password: true} = user <-
           Repo.get(User, actor.id) || {:error, :forbidden} do
      changeset =
        user
        |> User.password_changeset(attrs, hash: false)
        |> Ecto.Changeset.validate_change(:password, fn :password, new ->
          if password_matches?(user, new),
            do: [password: "choose a password that is different from the temporary one"],
            else: []
        end)

      if changeset.valid? do
        Multi.new()
        |> Multi.update(:user, fn _ ->
          user
          |> User.password_changeset(attrs)
          |> Ecto.Changeset.change(must_change_password: false, temporary_password_until: nil)
        end)
        |> Audit.log_multi(:log, actor, "password_set", fn _ -> [] end)
        |> Repo.transaction()
        |> case do
          {:ok, %{user: user}} -> {:ok, user}
          {:error, :user, changeset, _} -> {:error, changeset}
        end
      else
        {:error, %{changeset | action: :update}}
      end
    else
      %User{} -> {:error, :forbidden}
      error -> error
    end
  end

  @doc """
  Changes the signed-in user's own password; the current one must be given.

  The user is signed out everywhere else. `keep: token` is the session that asked,
  which stays signed in. After 5 wrong current passwords the form waits 5 minutes
  (`{:error, {:locked, until}}`). It has its own counter, so it never locks the
  user's sign-in.
  """
  @spec change_own_password(User.t(), String.t() | nil, map(), keyword()) ::
          {:ok, User.t()}
          | {:error, :forbidden | :wrong_password | {:locked, DateTime.t()}}
          | {:error, Ecto.Changeset.t()}
  def change_own_password(actor, current_password, attrs, opts \\ []) do
    with :ok <- Authz.authorize(actor, :change_own_password),
         %User{} = user <- Repo.get(User, actor.id) || {:error, :forbidden},
         :ok <- check_current_password(user, current_password || "") do
      Multi.new()
      |> Multi.update(:user, User.password_changeset(user, stringify(attrs)))
      |> Audit.log_multi(:log, actor, "password_change", fn _ -> [] end)
      |> Repo.transaction()
      |> case do
        {:ok, %{user: user}} ->
          sign_out_user(user.id, Keyword.take(opts, [:keep]))
          {:ok, user}

        {:error, :user, changeset, _} ->
          {:error, changeset}
      end
    end
  end

  defp check_current_password(user, password) do
    name = password_form_name(user)
    now = DateTime.utc_now()

    with :ok <- lock_status(name, now) do
      if Bcrypt.verify_pass(password, user.hashed_password) do
        clear_failures(name)
      else
        with {:error, :invalid} <- record_failure(name, now), do: {:error, :wrong_password}
      end
    else
      {:locked, until} -> {:error, {:locked, until}}
    end
  end

  @doc "The number of active Admins; the Users page warns when there is only one (CR-E2)."
  @spec active_admin_count() :: non_neg_integer()
  def active_admin_count do
    Repo.aggregate(from(u in User, where: u.role == :admin and u.active), :count)
  end

  ## Support recovery (no actor: run by the recovery tool on the computer itself)

  @doc "All Admin accounts, active or not, by username, for the recovery tool."
  @spec list_admins() :: [User.t()]
  def list_admins do
    Repo.all(from(u in User, where: u.role == :admin, order_by: u.username))
  end

  @doc """
  The support recovery tool's way back in (CR-D2, CR-D3). Run on the computer
  with its administrator rights, never from a screen of the app.

    * `{:existing, username}` gives that Admin a temporary password and
      reactivates the account if it was switched off.
    * `{:new, username}` creates a new Admin with a temporary password. It is
      refused while an Admin is active: pick one of them instead.

  Everyone is signed out. Logged as `admin_recovery`, with the operating-system
  user who ran the tool. Returns the temporary password once.
  """
  @spec recover_admin({:existing | :new, String.t()}, String.t()) ::
          {:ok, User.t(), String.t()}
          | {:error, :not_found | :not_admin | :admin_active}
          | {:error, Ecto.Changeset.t()}
  def recover_admin(target, os_user) do
    {temp, until} = new_temporary()

    Multi.new()
    |> Multi.run(:user, fn repo, _ -> recovery_target(repo, target, temp, until) end)
    |> Multi.delete_all(:sessions, Session)
    |> Audit.log_multi(:log, :system, "admin_recovery", fn %{user: user} ->
      [
        details: %{
          "username" => user.username,
          "os_user" => os_user,
          "created" => match?({:new, _}, target)
        }
      ]
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{user: user}} ->
        unlock_everywhere(user)
        {:ok, user, temp}

      {:error, :user, reason, _} ->
        {:error, reason}
    end
  end

  defp recovery_target(repo, {:existing, username}, temp, until) do
    case repo.get_by(User, username: User.normalize_username(username)) do
      nil ->
        {:error, :not_found}

      %User{role: :admin} = user ->
        user
        |> User.temporary_password_changeset(temp, until)
        |> Ecto.Changeset.change(active: true)
        |> repo.update()

      %User{} ->
        {:error, :not_admin}
    end
  end

  defp recovery_target(repo, {:new, username}, temp, until) do
    if repo.exists?(from(u in User, where: u.role == :admin and u.active)) do
      {:error, :admin_active}
    else
      %User{}
      |> User.new_user_changeset(%{"username" => username, "role" => "admin"})
      |> User.temporary_password_changeset(temp, until)
      |> repo.insert()
    end
  end

  @doc "Returns a changeset for the password forms."
  @spec change_password(map()) :: Ecto.Changeset.t()
  def change_password(attrs \\ %{}), do: User.password_changeset(%User{}, attrs, hash: false)

  ## Profile

  @photo_max_bytes 2_000_000
  @photo_types ~w(image/png image/jpeg image/webp)

  @doc "The largest profile photo, in bytes."
  def photo_max_bytes, do: @photo_max_bytes

  @doc """
  The name to show for a user, as they chose under Account: their username,
  their first name, or their first and last name.
  """
  @spec display_name(User.t() | map()) :: String.t()
  def display_name(%{display_as: "first", first_name: first}) when is_binary(first), do: first

  def display_name(%{display_as: "full", first_name: first} = user) when is_binary(first),
    do: Enum.join(Enum.reject([first, user.last_name], &is_nil/1), " ")

  def display_name(%{username: username}), do: username

  @doc "Returns a changeset for the profile form."
  @spec change_profile(User.t(), map()) :: Ecto.Changeset.t()
  def change_profile(%User{} = user, attrs \\ %{}), do: User.profile_changeset(user, attrs)

  @doc """
  Saves the signed-in user's own profile. The Activity log records which
  fields changed, with their old and new values.
  """
  @spec update_profile(User.t(), map()) ::
          {:ok, User.t()} | {:error, :forbidden} | {:error, Ecto.Changeset.t()}
  def update_profile(actor, attrs) do
    with :ok <- Authz.authorize(actor, :change_own_profile),
         %User{} = user <- Repo.get(User, actor.id) || {:error, :forbidden} do
      changeset = User.profile_changeset(user, stringify(attrs))

      cond do
        not changeset.valid? ->
          {:error, %{changeset | action: :update}}

        changeset.changes == %{} ->
          {:ok, user}

        true ->
          details =
            Map.new(changeset.changes, fn {field, new} ->
              {to_string(field), %{"old" => Map.get(user, field), "new" => new}}
            end)

          Multi.new()
          |> Multi.update(:user, changeset)
          |> Audit.log_multi(:log, actor, "profile_update", fn _ -> [details: details] end)
          |> Repo.transaction()
          |> case do
            {:ok, %{user: user}} -> {:ok, user}
            {:error, :user, changeset, _} -> {:error, changeset}
          end
      end
    end
  end

  @doc """
  Sets the signed-in user's photo from the bytes of a PNG, JPEG or WebP image
  of at most 2 MB, replacing any earlier one.
  """
  @spec put_photo(User.t(), binary()) ::
          {:ok, User.t()} | {:error, :forbidden} | {:error, String.t()}
  def put_photo(actor, data) when is_binary(data) do
    with :ok <- Authz.authorize(actor, :change_own_profile),
         %User{} = user <- Repo.get(User, actor.id) || {:error, :forbidden},
         :ok <- check_photo_size(data),
         {:ok, type} <- photo_type(data) do
      now = DateTime.utc_now()

      Multi.new()
      |> Multi.delete_all(:old, from(p in Photo, where: p.user_id == ^user.id))
      |> Multi.insert(:photo, %Photo{
        user_id: user.id,
        content_type: type,
        byte_size: byte_size(data),
        data: data
      })
      |> Multi.update(:user, Ecto.Changeset.change(user, photo_updated_at: now))
      |> Audit.log_multi(:log, actor, "photo_change", fn _ ->
        [details: %{"photo" => "added", "bytes" => byte_size(data)}]
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{user: user}} -> {:ok, user}
        {:error, _, _, _} -> {:error, "The photo could not be saved. Please try again."}
      end
    end
  end

  defp check_photo_size(data) when byte_size(data) == 0, do: {:error, "The file is empty."}

  defp check_photo_size(data) when byte_size(data) > @photo_max_bytes,
    do: {:error, "The photo is larger than 2 MB. Choose a smaller one."}

  defp check_photo_size(_data), do: :ok

  defp photo_type(data) do
    case Notes.image_type(data) do
      {:ok, type} when type in @photo_types -> {:ok, type}
      _ -> {:error, "Only PNG, JPEG and WebP photos can be used."}
    end
  end

  @doc "Removes the signed-in user's photo. Nothing happens if there is none."
  @spec delete_photo(User.t()) :: {:ok, User.t()} | {:error, :forbidden}
  def delete_photo(actor) do
    with :ok <- Authz.authorize(actor, :change_own_profile),
         %User{} = user <- Repo.get(User, actor.id) || {:error, :forbidden} do
      if is_nil(user.photo_updated_at) do
        {:ok, user}
      else
        {:ok, %{user: user}} =
          Multi.new()
          |> Multi.delete_all(:photo, from(p in Photo, where: p.user_id == ^user.id))
          |> Multi.update(:user, Ecto.Changeset.change(user, photo_updated_at: nil))
          |> Audit.log_multi(:log, actor, "photo_change", fn _ ->
            [details: %{"photo" => "removed"}]
          end)
          |> Repo.transaction()

        {:ok, user}
      end
    end
  end

  @doc """
  A user's photo, for any signed-in user: names and photos are shown next to
  people's work, as usernames already are.
  """
  @spec get_photo(User.t(), term()) :: {:ok, Photo.t()} | {:error, :forbidden | :not_found}
  def get_photo(%User{active: true}, user_id) do
    with {int, ""} <- Integer.parse(to_string(user_id)),
         %Photo{} = photo <- Repo.get_by(Photo, user_id: int) do
      {:ok, photo}
    else
      _ -> {:error, :not_found}
    end
  end

  def get_photo(_actor, _user_id), do: {:error, :forbidden}

  defp stringify(attrs), do: Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
end

defmodule Notepad.Release do
  @moduledoc """
  Tasks run from the installed release, outside the app: no window and no web
  server, only the database.

  ## The support recovery tool (change request D)

  Gives an Admin a temporary password when nobody can sign in as an Admin. It
  needs the computer's administrator rights, which the wrappers check before
  they start it:

    * Linux and macOS: `sudo osworks-notepad recover-admin`
      (`packaging/osworks-notepad`)
    * Windows: Start menu, OSWORKS Notepad Recovery
      (`packaging/windows/recover-admin.cmd`)

  Both run

      bin/notepad eval "Notepad.Release.recover_admin(System.argv())" [--user NAME | --new NAME]

  With no arguments it asks which Admin to recover. For OSWORKS technical
  support only; how to use it is in the internal support guide, not here.
  """

  alias Notepad.{Accounts, LocalTime, Repo}
  alias Notepad.Accounts.User

  @doc """
  Runs the recovery tool and stops the VM with its exit code: 0 when a
  temporary password was set, 1 when not, 2 for a usage error.
  """
  @spec recover_admin([String.t()]) :: :ok | no_return()
  def recover_admin(argv) do
    case run_recover_admin(argv) do
      0 -> :ok
      code -> System.halt(code)
    end
  end

  @doc """
  The recovery tool without stopping the VM; returns the exit code. Reads
  answers from standard input and writes to standard output.
  """
  @spec run_recover_admin([String.t()]) :: non_neg_integer()
  def run_recover_admin(argv) do
    case parse(argv) do
      :help ->
        IO.puts(usage())
        0

      :error ->
        IO.puts(:stderr, usage())
        2

      mode ->
        Application.load(:notepad)

        if database_missing?() do
          not_set_up()
        else
          # As at app start: keep the database files writable by the osworks-notepad group.
          Notepad.DataFiles.prepare_installed()

          {:ok, code, _apps} =
            Ecto.Migrator.with_repo(
              Repo,
              fn repo ->
                # An update that was installed but not opened yet.
                Ecto.Migrator.run(repo, :up, all: true, log: false)
                recover(mode)
              end,
              pool_size: Repo.migration_pool_size()
            )

          code
        end
    end
  end

  defp parse([]), do: :interactive
  defp parse(["--user", name]) when name != "", do: {:existing, name}
  defp parse(["--new", name]) when name != "", do: {:new, name}
  defp parse([flag]) when flag in ["--help", "-h", "help"], do: :help
  defp parse(_), do: :error

  defp usage do
    """
    Usage: osworks-notepad recover-admin [--user NAME | --new NAME]

    Gives an Admin a temporary password and signs everyone out.
      (no options)   ask which Admin
      --user NAME    the Admin called NAME; switched back on if switched off
      --new NAME     a new Admin called NAME, only when no Admin can sign in
    """
  end

  # SQLite would otherwise create an empty database file.
  defp database_missing? do
    case Application.get_env(:notepad, Repo, [])[:database] do
      path when is_binary(path) -> not File.exists?(path)
      _ -> false
    end
  end

  defp not_set_up do
    IO.puts("Notepad has not been set up yet. Open it and create the first Admin.")
    1
  end

  defp recover(mode) do
    if Repo.exists?(User), do: choose(mode), else: not_set_up()
  end

  defp choose(:interactive) do
    admins = Accounts.list_admins()
    can_add? = not Enum.any?(admins, & &1.active)

    IO.puts("Admins on this computer:\n")

    admins
    |> Enum.with_index(1)
    |> Enum.each(fn {admin, i} ->
      status = if admin.active, do: "", else: "  (switched off)"
      IO.puts("  #{i}. #{admin.username}#{status}")
    end)

    if can_add?, do: IO.puts("  n. A new Admin")
    IO.puts("")

    choices =
      case {length(admins), can_add?} do
        {0, _} -> "n"
        {1, false} -> "1"
        {1, true} -> "1 or n"
        {count, false} -> "1-#{count}"
        {count, true} -> "1-#{count} or n"
      end

    answer = ask("Which one? [#{choices}] ")

    cond do
      can_add? and answer in ["n", "N"] ->
        case ask("Username for the new Admin: ") do
          "" -> cancelled()
          name -> confirm({:new, name}, "Create the Admin #{name}")
        end

      admin = pick(admins, answer) ->
        confirm({:existing, admin.username}, "Give #{admin.username} a temporary password")

      true ->
        cancelled()
    end
  end

  defp choose(target), do: apply_recovery(target)

  defp pick(admins, answer) do
    case Integer.parse(answer) do
      {i, ""} when i >= 1 -> Enum.at(admins, i - 1)
      _ -> nil
    end
  end

  defp confirm(target, question) do
    if ask("#{question} and sign everyone out? [y/N] ") in ["y", "Y", "yes", "Yes"],
      do: apply_recovery(target),
      else: cancelled()
  end

  defp ask(prompt) do
    case IO.gets(prompt) do
      answer when is_binary(answer) -> String.trim(answer)
      _ -> ""
    end
  end

  defp cancelled do
    IO.puts("Nothing was changed.")
    1
  end

  defp apply_recovery({_, name} = target) do
    case Accounts.recover_admin(target, os_user()) do
      {:ok, user, temp} ->
        IO.puts("""

        #{user.username}'s temporary password:

            #{temp}

        It works once, until #{LocalTime.format(user.temporary_password_until)}.
        Everyone has been signed out. Sign in as #{user.username} with it, then
        choose a new password. This is recorded in the Activity log.
        """)

        0

      {:error, :not_found} ->
        IO.puts("There is no user called #{name}. Nothing was changed.")
        1

      {:error, :not_admin} ->
        IO.puts("#{name} is not an Admin. Nothing was changed.")
        1

      {:error, :admin_active} ->
        IO.puts(
          "An Admin can still sign in, so no new Admin was made. Recover one of them instead."
        )

        1

      {:error, %Ecto.Changeset{} = changeset} ->
        IO.puts("Could not create #{name}: #{errors(changeset)}. Nothing was changed.")
        1
    end
  end

  defp errors(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, opts} ->
      Enum.reduce(opts, msg, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
    |> Enum.map_join("; ", fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)
  end

  # The person who ran the tool, for the log (CR-D3).
  defp os_user do
    Enum.find_value(~w(SUDO_USER USERNAME USER), "unknown", fn var ->
      case System.get_env(var) do
        value when value in [nil, ""] -> nil
        value -> value
      end
    end)
  end
end

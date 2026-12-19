# Notepad: Restoring Admin access (support recovery tool)

**OSWORKS** · For OSWORKS support and technicians · Version 0.3.0, 19 Dec 2026

Use this when **no Admin can sign in** to Notepad on a computer. For example, the only Admin forgot their
password, or every Admin was switched off. If another Admin can still sign in, that Admin should use
**Users → Password** instead. The tool is not needed then.

The tool runs on the computer itself and needs **administrator rights** (root on Linux and macOS, an administrator on
Windows). It needs no internet connection. Notepad does not need to be closed first.

## What it does

1. It gives an Admin a **temporary password** of the form `WORD-1234-WORD` and prints it once. The temporary
   password works for **one sign-in, within 7 days**. Letter case doesn't matter.
2. It **signs everyone out**. Open windows go to the sign-in page at their next action, or within 30 seconds.
3. After signing in with the temporary password, the Admin must **choose a new password** before Notepad opens.
4. It writes an **`admin_recovery`** entry to the Activity log, with the Admin's username and the operating-system
   user who ran the tool. The password itself is never stored or logged.

An Admin who was switched off is switched back on. If **no Admin can sign in at all**, the tool can instead create a
new Admin. It never deletes users, notes or log entries.

## Linux (Debian, aBCOS, Ubuntu)

Open a terminal and run:

```sh
sudo osworks-notepad recover-admin
```

It lists the Admins on the computer and asks which one to recover, then asks for confirmation:

```text
Admins on this computer:

  1. meena
  2. arun  (switched off)

Which one? [1-2] 1
Give meena a temporary password and sign everyone out? [y/N] y

meena's temporary password:

    MANGO-4829-OTTER

It works once, until 26 Dec 2026, 10:42.
Everyone has been signed out. Sign in as meena with it, then
choose a new password. This is recorded in the Activity log.
```

Answering anything other than `y` changes nothing. In a script, name the Admin instead of choosing from the list:

```sh
sudo osworks-notepad recover-admin --user meena     # this Admin (switched back on if needed)
sudo osworks-notepad recover-admin --new support1   # a new Admin, only if no Admin can sign in
sudo osworks-notepad recover-admin --help
```

The tool runs Notepad's backend with the `notepad` group, as the user who ran `sudo`, so it leaves no root-owned files
in `/var/lib/notepad-poc`. Without `sudo` it stops with "Run it with administrator rights" and changes nothing.

## macOS

Open **Terminal** and run the same command. macOS asks for an administrator's password:

```sh
sudo osworks-notepad recover-admin
```

The options are the same as on Linux. The installer puts the command in `/usr/local/bin`. If it is missing, run the
copy inside the app instead:

```sh
sudo "/Applications/OSWORKS Notepad.app/Contents/Resources/osworks-notepad" recover-admin
```

## Windows

Open **Start → OSWORKS Notepad Recovery**. Windows asks for administrator approval (UAC). Then the tool asks the same
questions as on Linux, in its own window, and waits for a key at the end. If approval is refused, it says so and
changes nothing.

To pass options, open **Command Prompt as administrator** and run:

```bat
"C:\Program Files\OSWORKS Notepad\recover-admin.cmd" --user meena
```

## Checking it afterwards

1. Sign in as the recovered Admin with the temporary password. Notepad opens **Choose your password**. Nothing else
   opens until a new password is set.
2. Open **Admin → Activity** and filter by the action **Admin recovery**. The entry shows the actor `system`, the
   Admin's username, the operating-system user who ran the tool, and whether the Admin was created.
3. Suggest a **second Admin** (Users → Add user, role Admin), so the tool isn't needed next time. Notepad shows a
   warning on the Users page while only one Admin can sign in.

## Messages

| Message | Meaning |
| --- | --- |
| Run it with administrator rights | The tool was run without `sudo` or administrator approval. Nothing was changed. |
| Notepad has not been set up yet | Notepad was installed but never opened. Open it and create the first Admin there. |
| There is no user called NAME | The name after `--user` doesn't exist. Run without options to see the list. |
| NAME is not an Admin | The tool only recovers Admins. An Admin can reset a User's password in the app. |
| An Admin can still sign in, so no new Admin was made | `--new` is refused while an active Admin exists. Recover that Admin instead. |
| Nothing was changed | The question was answered with anything other than `y`. |

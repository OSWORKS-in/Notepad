defmodule Notepad.Backup.Crypt do
  @moduledoc """
  The password on a backup file.

  A backup with a password is the ordinary backup file, encrypted:

      "OSNBKENC" | version | rounds | salt | nonce prefix | check | blocks…

    * The key is made from the password with PBKDF2-HMAC-SHA256 and a random
      salt, so every file has its own key and guessing a password is slow.
    * The file is split into blocks of 1 MiB, each sealed with AES-256-GCM. A
      block's nonce holds its number and whether it is the last one, and every
      block is tied to the header, so a file with a byte changed, or with blocks
      cut off, repeated or put in another order, is refused.
    * `check` seals nothing, only the header. It tells a wrong password from a
      damaged file before any block is read.

  The password is kept nowhere. Without it nobody can open the file.
  """

  @magic "OSNBKENC"
  @version 1
  @rounds 600_000
  # A file says how many rounds its key needs. More than this is not from this
  # app, and would only keep the computer busy.
  @max_rounds 5_000_000
  @block 1_048_576
  @tag 16
  @header_size 8 + 1 + 4 + 16 + 7 + @tag

  @min_password 8
  @max_password 200

  @type reason :: :wrong_password | :damaged | File.posix()

  @doc "True when the file is a backup with a password."
  @spec encrypted?(String.t()) :: boolean()
  def encrypted?(path) do
    case File.open(path, [:read, :binary, :raw], &:file.read(&1, byte_size(@magic))) do
      {:ok, {:ok, @magic}} -> true
      _ -> false
    end
  end

  @doc "Checks a new password and its repeat. Returns `:ok`, or the field to change and why."
  @spec check_new_password(term(), term()) ::
          :ok | {:error, {:password | :password_repeat, String.t()}}
  def check_new_password(password, repeat) do
    cond do
      not is_binary(password) or not String.valid?(password) or password == "" ->
        {:error, {:password, "enter a password"}}

      String.length(password) < @min_password ->
        {:error, {:password, "use at least #{@min_password} characters"}}

      String.length(password) > @max_password ->
        {:error, {:password, "use at most #{@max_password} characters"}}

      password != repeat ->
        {:error, {:password_repeat, "the two passwords are not the same"}}

      true ->
        :ok
    end
  end

  @doc "Writes `source` to `target`, encrypted with the password."
  @spec encrypt(String.t(), String.t(), String.t()) :: :ok | {:error, reason()}
  def encrypt(source, target, password) do
    salt = :crypto.strong_rand_bytes(16)
    prefix = :crypto.strong_rand_bytes(7)
    head = <<@magic, @version, @rounds::32, salt::binary, prefix::binary>>
    key = key(password, salt, @rounds)
    {"", check} = seal(key, nonce(prefix, 0, :check), "", head)

    copy(source, target, fn input, output ->
      with :ok <- :file.write(output, [head, check]) do
        each_block(input, @block, fn block, number, last ->
          {sealed, tag} = seal(key, nonce(prefix, number, last), block, head)
          :file.write(output, [sealed, tag])
        end)
      end
    end)
  end

  @doc "Writes the backup inside `source` to `target`, given the right password."
  @spec decrypt(String.t(), String.t(), String.t()) :: :ok | {:error, reason()}
  def decrypt(source, target, password) do
    copy(source, target, fn input, output ->
      with {:ok, header} <- :file.read(input, @header_size),
           {:ok, key, prefix, head} <- open_header(header, password) do
        each_block(input, @block + @tag, fn block, number, last ->
          case open(key, nonce(prefix, number, last), block, head) do
            data when is_binary(data) -> :file.write(output, data)
            :error -> {:error, :damaged}
          end
        end)
      else
        :eof -> {:error, :damaged}
        error -> error
      end
    end)
  end

  defp open_header(
         <<@magic, @version, rounds::32, salt::binary-16, prefix::binary-7, check::binary-@tag>>,
         password
       )
       when rounds in 1..@max_rounds do
    head = <<@magic, @version, rounds::32, salt::binary, prefix::binary>>
    key = key(password, salt, rounds)

    case open(key, nonce(prefix, 0, :check), check, head) do
      "" -> {:ok, key, prefix, head}
      :error -> {:error, :wrong_password}
    end
  end

  defp open_header(_header, _password), do: {:error, :damaged}

  # Composed the same way on every system, so a password with an accent or in an
  # Indian script typed on Windows opens the file on Linux.
  defp key(password, salt, rounds) do
    :crypto.pbkdf2_hmac(:sha256, String.normalize(password, :nfc), salt, rounds, 32)
  end

  # 12 bytes: the file's random part, the block's number and its kind.
  defp nonce(prefix, number, kind) do
    <<prefix::binary, number::32, if(kind == :check, do: 2, else: if(kind, do: 1, else: 0))>>
  end

  defp seal(key, nonce, data, head) do
    :crypto.crypto_one_time_aead(:aes_256_gcm, key, nonce, data, head, @tag, true)
  end

  defp open(key, nonce, sealed, head) when byte_size(sealed) >= @tag do
    size = byte_size(sealed) - @tag
    <<data::binary-size(^size), tag::binary>> = sealed
    :crypto.crypto_one_time_aead(:aes_256_gcm, key, nonce, data, head, tag, false)
  end

  defp open(_key, _nonce, _sealed, _head), do: :error

  # Calls fun.(block, number, last?) for each block. The next block is read
  # first, because only then is it known whether this one is the last.
  defp each_block(input, size, fun) do
    case :file.read(input, size) do
      {:ok, block} -> each_block(input, size, block, 0, fun)
      :eof -> {:error, :damaged}
      error -> error
    end
  end

  defp each_block(input, size, block, number, fun) do
    case :file.read(input, size) do
      {:ok, next} ->
        with :ok <- fun.(block, number, false),
             do: each_block(input, size, next, number + 1, fun)

      :eof ->
        fun.(block, number, true)

      error ->
        error
    end
  end

  # The target is made for this user only, before anything is written to it. It
  # is deleted again when the copy fails.
  defp copy(source, target, fun) do
    with {:ok, input} <- :file.open(source, [:read, :raw, :binary]) do
      try do
        with {:ok, output} <- :file.open(target, [:write, :exclusive, :raw, :binary]) do
          _ = File.chmod(target, 0o600)

          result =
            try do
              with :ok <- fun.(input, output), do: :file.sync(output)
            after
              :file.close(output)
            end

          if result != :ok, do: File.rm(target)
          result
        end
      after
        :file.close(input)
      end
    end
  end
end

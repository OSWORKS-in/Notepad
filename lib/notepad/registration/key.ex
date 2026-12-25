defmodule Notepad.Registration.Key do
  @moduledoc """
  Recovery keys (change request CR-C1): 20 characters of Crockford base32,
  exactly 100 random bits, shown in five groups of four, e.g.
  `RK7Q-M2XD-94PL-TWEN-8HJC`.

  Crockford's alphabet leaves out I, L, O and U, so a key read from paper
  cannot be mistyped as a look-alike: typed keys are upper-cased, spaces and
  dashes dropped, O read as 0 and I or L as 1.

  Only `hash/1` of a key is kept (`Notepad.Registration`). While a key waits for
  its email it is kept too, encrypted with the app's own secret (`seal/1`): the
  secret is not in the database, so the database alone does not give the key.
  """

  @alphabet ~c"0123456789ABCDEFGHJKMNPQRSTVWXYZ"
  @length 20

  @sealed "sealed:"
  @salt "recovery key waiting for its email"

  @doc "A new random key, grouped for reading."
  @spec generate() :: String.t()
  def generate do
    <<bits::size(100), _::size(4)>> = :crypto.strong_rand_bytes(13)

    for(<<(i::size(5) <- <<bits::size(100)>>)>>, into: "", do: <<Enum.at(@alphabet, i)>>)
    |> group()
  end

  @doc """
  The key as typed, in canonical form (no groups), or `:error` when it cannot
  be a key.
  """
  @spec normalize(term()) :: {:ok, String.t()} | :error
  def normalize(typed) when is_binary(typed) do
    key =
      typed
      |> String.upcase()
      |> String.replace(~r/[\s\-]/u, "")
      |> String.replace("O", "0")
      |> String.replace(["I", "L"], "1")

    if String.length(key) == @length and
         Enum.all?(String.to_charlist(key), &(&1 in @alphabet)),
       do: {:ok, key},
       else: :error
  end

  def normalize(_), do: :error

  @doc "The hash kept for a key: hex SHA-256 of its canonical form."
  @spec hash(String.t()) :: String.t()
  def hash(key) do
    {:ok, canonical} = normalize(key)
    :crypto.hash(:sha256, canonical) |> Base.encode16(case: :lower)
  end

  @doc "True when `typed` is the key whose hash is `key_hash` (constant time)."
  @spec matches?(term(), String.t() | nil) :: boolean()
  def matches?(typed, key_hash) when is_binary(key_hash) do
    case normalize(typed) do
      {:ok, canonical} -> Plug.Crypto.secure_compare(hash(canonical), key_hash)
      :error -> false
    end
  end

  def matches?(_typed, _key_hash), do: false

  @doc "A key encrypted with the app's secret, to keep until it is emailed."
  @spec seal(String.t()) :: String.t()
  def seal(key), do: @sealed <> Plug.Crypto.encrypt(secret(), @salt, key)

  @doc """
  The key in a kept value, or `:error` when this app's secret did not encrypt it.
  Versions before this one kept the key as it is; such a value is still read.
  """
  @spec unseal(String.t()) :: {:ok, String.t()} | :error
  def unseal(@sealed <> sealed) do
    case Plug.Crypto.decrypt(secret(), @salt, sealed, max_age: :infinity) do
      {:ok, key} -> {:ok, key}
      {:error, _} -> :error
    end
  end

  def unseal(kept) do
    with {:ok, canonical} <- normalize(kept), do: {:ok, group(canonical)}
  end

  # From the settings, not the endpoint: a release command runs without it.
  defp secret do
    :notepad
    |> Application.fetch_env!(NotepadWeb.Endpoint)
    |> Keyword.fetch!(:secret_key_base)
  end

  @doc "Groups a canonical key as `XXXX-XXXX-XXXX-XXXX-XXXX`."
  @spec group(String.t()) :: String.t()
  def group(key) do
    key |> String.graphemes() |> Enum.chunk_every(4) |> Enum.map_join("-", &Enum.join/1)
  end
end

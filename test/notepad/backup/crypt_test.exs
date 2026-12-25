defmodule Notepad.Backup.CryptTest do
  use ExUnit.Case, async: true

  alias Notepad.Backup.Crypt
  import Notepad.Fixtures, only: [tmp_folder: 1]

  @password "a long password"
  # The header, then blocks of 1 MiB with 16 bytes each to check them.
  @header 52
  @block 1_048_576 + 16

  setup do
    dir = tmp_folder("crypt")
    plain = Path.join(dir, "plain")
    # Three blocks: two full, one short.
    data = :crypto.strong_rand_bytes(2 * 1_048_576 + 100)
    File.write!(plain, data)
    locked = Path.join(dir, "locked")
    :ok = Crypt.encrypt(plain, locked, @password)
    %{dir: dir, data: data, locked: locked, out: Path.join(dir, "out")}
  end

  defp change(locked, fun), do: File.write!(locked, fun.(File.read!(locked)))

  defp refused(locked, out) do
    assert {:error, reason} = Crypt.decrypt(locked, out, @password)
    refute File.exists?(out), "nothing of a refused file is kept"
    reason
  end

  test "gives back the same bytes, readable by this user only", ctx do
    assert :ok = Crypt.decrypt(ctx.locked, ctx.out, @password)
    assert File.read!(ctx.out) == ctx.data
    if match?({:unix, _}, :os.type()), do: assert(mode(ctx.out) == 0o600)
  end

  test "the end of a full block is found too", ctx do
    plain = Path.join(ctx.dir, "even")
    File.write!(plain, binary_part(ctx.data, 0, 1_048_576))
    :ok = Crypt.encrypt(plain, plain <> ".locked", @password)
    assert :ok = Crypt.decrypt(plain <> ".locked", ctx.out, @password)
    assert File.read!(ctx.out) == File.read!(plain)
  end

  test "the same file and password never give the same bytes twice", ctx do
    again = Path.join(ctx.dir, "again")
    :ok = Crypt.encrypt(Path.join(ctx.dir, "plain"), again, @password)
    refute File.read!(again) == File.read!(ctx.locked)
  end

  test "a wrong password is told apart from a damaged file", ctx do
    assert {:error, :wrong_password} = Crypt.decrypt(ctx.locked, ctx.out, "another password")
    refute File.exists?(ctx.out)

    change(ctx.locked, fn data ->
      <<head::binary-size(@header + 10), byte, rest::binary>> = data
      <<head::binary, Bitwise.bxor(byte, 1), rest::binary>>
    end)

    assert refused(ctx.locked, ctx.out) == :damaged
  end

  test "a file cut off between two blocks is refused", ctx do
    change(ctx.locked, &binary_part(&1, 0, @header + 2 * @block))
    assert refused(ctx.locked, ctx.out) == :damaged
  end

  test "a file cut off after its header is refused", ctx do
    change(ctx.locked, &binary_part(&1, 0, @header))
    assert refused(ctx.locked, ctx.out) == :damaged
    change(ctx.locked, &binary_part(&1, 0, 20))
    assert refused(ctx.locked, ctx.out) == :damaged
  end

  test "blocks in another order are refused", ctx do
    change(ctx.locked, fn data ->
      <<head::binary-size(@header), a::binary-size(@block), b::binary-size(@block), rest::binary>> =
        data

      head <> b <> a <> rest
    end)

    assert refused(ctx.locked, ctx.out) == :damaged
  end

  test "a file that asks for endless work is refused at once", ctx do
    change(ctx.locked, fn <<start::binary-9, _rounds::32, rest::binary>> ->
      <<start::binary, 0xFFFFFFFF::32, rest::binary>>
    end)

    assert refused(ctx.locked, ctx.out) == :damaged
  end

  test "a new password must be long enough and typed twice" do
    assert :ok = Crypt.check_new_password("12345678", "12345678")
    assert {:error, {:password, _}} = Crypt.check_new_password(nil, nil)
    assert {:error, {:password, _}} = Crypt.check_new_password("1234567", "1234567")
    assert {:error, {:password, _}} = Crypt.check_new_password(String.duplicate("x", 201), nil)
    assert {:error, {:password_repeat, _}} = Crypt.check_new_password("12345678", "12345679")
  end

  defp mode(path), do: Bitwise.band(File.stat!(path).mode, 0o777)
end

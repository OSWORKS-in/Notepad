defmodule Notepad.Import.ZipTest do
  @moduledoc "How much a Word or Excel file may unpack to."
  use ExUnit.Case, async: true

  alias Notepad.Import.Zip

  @part 15_000_000

  defp zip(parts) do
    files = for {name, data} <- parts, do: {String.to_charlist(name), data}
    {:ok, {_, bin}} = :zip.create(~c"file.zip", files, [:memory])
    bin
  end

  # The same zip, whose list of parts says that each one is a single byte.
  defp claiming_small(bin, size) do
    :binary.replace(bin, <<size::little-32>>, <<1::little-32>>, [:global])
  end

  test "parts are read whole" do
    {:ok, zip} = Zip.open(zip([{"a.xml", "<a/>"}, {"b/c.txt", String.duplicate("text ", 500)}]))
    assert Enum.sort(Zip.names(zip)) == ["a.xml", "b/c.txt"]
    assert Zip.read(zip, "a.xml") == {:ok, "<a/>"}
    assert Zip.read(zip, "b/c.txt") == {:ok, String.duplicate("text ", 500)}
    assert Zip.read(zip, "missing") == {:error, :missing}
  end

  test "a file that says it unpacks to over 60 MB is refused" do
    data = :binary.copy(" ", @part)
    assert {:error, :bad_zip} = Zip.open(zip(for i <- 1..5, do: {"#{i}.xml", data}))
  end

  test "the total counts what was really unpacked, whatever sizes the file gives" do
    data = :binary.copy(" ", @part)
    bin = zip(for i <- 1..6, do: {"#{i}.xml", data}) |> claiming_small(@part)
    assert {:ok, zip} = Zip.open(bin)

    read = for i <- 1..6, do: elem(Zip.read(zip, "#{i}.xml"), 0)
    assert read == [:ok, :ok, :ok, :ok, :error, :error]
  end

  test "reading one part again and again counts each time" do
    {:ok, zip} = Zip.open(zip([{"sheet.xml", :binary.copy(" ", @part)}]))
    read = for _ <- 1..6, do: elem(Zip.read(zip, "sheet.xml"), 0)
    assert read == [:ok, :ok, :ok, :ok, :error, :error]
  end
end

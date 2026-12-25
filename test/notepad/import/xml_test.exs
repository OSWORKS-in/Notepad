defmodule Notepad.Import.XmlTest do
  @moduledoc "The encodings and declarations an imported Word or Excel part may have."
  use ExUnit.Case, async: true

  alias Notepad.Import.Xml

  @text "வணக்கம் ₹ é & x"
  @element "<doc>வணக்கம் ₹ é &amp; x</doc>"

  defp text(xml) do
    collect = fn
      {:text, text}, acc -> acc <> text
      _, acc -> acc
    end

    Xml.parse(xml, collect, "")
  end

  defp utf16(text, order), do: :unicode.characters_to_binary(text, :utf8, {:utf16, order})

  test "UTF-8, with or without a declaration or a mark" do
    for start <- [
          "",
          "\uFEFF",
          ~s(<?xml version="1.0"?>),
          ~s(<?xml version='1.0' encoding='utf-8' standalone='yes'?>\n),
          ~s(\uFEFF<?xml version="1.0" encoding="UTF-8"?>)
        ] do
      assert text(start <> @element) == {:ok, @text}
    end
  end

  test "UTF-16, with or without a mark" do
    xml = ~s(<?xml version="1.0" encoding="UTF-16"?>) <> @element

    assert text(<<0xFF, 0xFE>> <> utf16(xml, :little)) == {:ok, @text}
    assert text(<<0xFE, 0xFF>> <> utf16(xml, :big)) == {:ok, @text}
    assert text(utf16(xml, :little)) == {:ok, @text}
    assert text(utf16(@element, :big)) == {:ok, @text}
  end

  test "Latin-1" do
    xml = ~s(<?xml version="1.0" encoding="ISO-8859-1"?><doc>caf) <> <<0xE9>> <> "</doc>"
    assert text(xml) == {:ok, "café"}
  end

  test "a DOCTYPE or an entity is refused in every encoding" do
    xml = ~s(<!DOCTYPE doc [<!ENTITY a "aaaa">]><doc>&a;</doc>)

    for xml <- [xml, ~s(<?xml version="1.0"?>\n) <> xml] do
      assert text(xml) == {:error, :bad_xml}
      assert text("\uFEFF" <> xml) == {:error, :bad_xml}

      for {order, mark} <- [little: <<0xFF, 0xFE>>, big: <<0xFE, 0xFF>>] do
        assert text(utf16(xml, order)) == {:error, :bad_xml}
        assert text(mark <> utf16(xml, order)) == {:error, :bad_xml}
      end
    end
  end

  test "an encoding that is not known, or not the one the text has, is refused" do
    assert text(~s(<?xml version="1.0" encoding="UTF-7"?><doc>x</doc>)) == {:error, :bad_xml}
    assert text(~s(<?xml version="1.0" encoding="UTF-16"?><doc>x</doc>)) == {:error, :bad_xml}
    assert text(~s(<?xml version="1.0" encoding="cp037"?><doc>x</doc>)) == {:error, :bad_xml}
    assert text("<doc>" <> <<0xE9>> <> "</doc>") == {:error, :bad_xml}

    utf32 = :unicode.characters_to_binary("<doc>x</doc>", :utf8, {:utf32, :little})
    assert text(utf32) == {:error, :bad_xml}
    assert text(<<0xFF, 0xFE, 0, 0>> <> utf32) == {:error, :bad_xml}
  end
end

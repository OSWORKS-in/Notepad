defmodule Notepad.NotesContentTest do
  use ExUnit.Case, async: true

  alias Notepad.Notes.Content

  doctest Notepad.Notes.Content

  defp doc(blocks), do: %{"type" => "doc", "content" => blocks}
  defp p(text, marks \\ nil), do: para([text(text, marks)])
  defp para(inline), do: %{"type" => "paragraph", "content" => inline}

  defp text(text, nil), do: %{"type" => "text", "text" => text}
  defp text(text, marks), do: %{"type" => "text", "text" => text, "marks" => marks}

  describe "clean/2" do
    test "keeps allowed nodes, marks and attributes and drops anything else" do
      input =
        doc([
          %{
            "type" => "heading",
            "attrs" => %{"level" => 2, "textAlign" => "center", "onclick" => "x"},
            "content" => [text("Rent", [%{"type" => "bold"}])]
          },
          %{"type" => "paragraph", "attrs" => %{"style" => "color:red"}, "content" => []}
        ])

      assert {:ok, clean} = Content.clean(input, 1)
      [heading, para] = clean["content"]
      assert heading["attrs"] == %{"level" => 2, "textAlign" => "center"}

      assert [%{"type" => "text", "text" => "Rent", "marks" => [%{"type" => "bold"}]}] =
               heading["content"]

      refute Map.has_key?(para["attrs"] || %{}, "style")
    end

    test "rejects marks that are not offered" do
      assert {:error, _} = Content.clean(doc([p("x", [%{"type" => "link"}])]), 1)
    end

    test "rejects unknown node types and parts in the wrong place" do
      assert {:error, _} = Content.clean(doc([%{"type" => "script", "content" => []}]), 1)
      assert {:error, _} = Content.clean(doc([text("loose text", nil)]), 1)
      assert {:error, _} = Content.clean(%{"type" => "paragraph"}, 1)
      assert {:error, _} = Content.clean("<p>html</p>", 1)
    end

    test "colours must be hex and fonts one of the three offered" do
      bad_colour = doc([p("x", [%{"type" => "textStyle", "attrs" => %{"color" => "red;x"}}])])
      good = doc([p("x", [%{"type" => "textStyle", "attrs" => %{"color" => "#ff0000"}}])])
      bad_font = doc([p("x", [%{"type" => "textStyle", "attrs" => %{"fontFamily" => "Comic"}}])])

      assert {:ok, %{"content" => [%{"content" => [%{"marks" => marks}]}]}} =
               Content.clean(good, 1)

      assert [%{"type" => "textStyle", "attrs" => %{"color" => "#ff0000"}}] = marks

      for bad <- [bad_colour, bad_font] do
        case Content.clean(bad, 1) do
          {:error, _} ->
            :ok

          {:ok, %{"content" => [%{"content" => [piece]}]}} ->
            refute Map.has_key?(piece, "marks")
        end
      end
    end

    test "an image must be one of this note's own" do
      own = doc([%{"type" => "image", "attrs" => %{"src" => "/notes/7/assets/3"}}])
      other = doc([%{"type" => "image", "attrs" => %{"src" => "/notes/8/assets/3"}}])
      outside = doc([%{"type" => "image", "attrs" => %{"src" => "https://example.com/a.png"}}])

      assert {:ok, _} = Content.clean(own, 7)
      assert {:error, _} = Content.clean(other, 7)
      assert {:error, _} = Content.clean(outside, 7)
      assert {:error, _} = Content.clean(own, nil)
    end

    test "rejects documents nested too deeply" do
      deep =
        Enum.reduce(1..40, p("x"), fn _, inner ->
          %{"type" => "blockquote", "content" => [inner]}
        end)

      assert {:error, _} = Content.clean(doc([deep]), 1)
    end
  end

  describe "derive_body/1, outline/1 and stats/1" do
    setup do
      %{
        doc:
          doc([
            %{"type" => "heading", "attrs" => %{"level" => 1}, "content" => [text("Plan", nil)]},
            p("First line"),
            %{
              "type" => "bulletList",
              "content" => [%{"type" => "listItem", "content" => [p("milk")]}]
            },
            %{
              "type" => "taskList",
              "content" => [
                %{"type" => "taskItem", "attrs" => %{"checked" => true}, "content" => [p("pay")]}
              ]
            },
            %{"type" => "heading", "attrs" => %{"level" => 2}, "content" => [text("Later", nil)]}
          ])
      }
    end

    test "the plain text keeps lists readable", %{doc: doc} do
      body = Content.derive_body(doc)
      assert body =~ "Plan"
      assert body =~ "First line"
      assert body =~ "- milk"
      assert body =~ "[x] pay"
    end

    test "the outline lists the headings in order", %{doc: doc} do
      assert [%{level: 1, text: "Plan"}, %{level: 2, text: "Later"}] = Content.outline(doc)
    end

    test "from_text turns plain text into paragraphs that give the same text back" do
      text = "one\n\ntwo"
      assert Content.derive_body(Content.from_text(text)) =~ "two"
      assert Content.stats(text).words == 2
    end
  end
end

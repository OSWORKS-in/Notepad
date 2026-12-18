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

    test "drops marks that are not offered and keeps the text" do
      input = doc([p("x", [%{"type" => "link"}, %{"type" => "bold"}, %{"type" => "bold"}])])

      assert {:ok, %{"content" => [%{"content" => [piece]}]}} = Content.clean(input, 1)
      assert piece == %{"type" => "text", "text" => "x", "marks" => [%{"type" => "bold"}]}
    end

    test "unwraps unknown nodes and wraps loose text in a paragraph" do
      assert {:ok, %{"content" => [%{"type" => "paragraph", "content" => [%{"text" => "hi"}]}]}} =
               Content.clean(doc([%{"type" => "script", "content" => [p("hi")]}]), 1)

      assert {:ok, %{"type" => "doc"} = empty} =
               Content.clean(doc([%{"type" => "script", "content" => []}]), 1)

      refute Map.has_key?(empty, "content")

      assert {:ok,
              %{"content" => [%{"type" => "paragraph", "content" => [%{"text" => "loose"}]}]}} =
               Content.clean(doc([text("loose", nil)]), 1)
    end

    test "something that is not a document is still refused, with a reason" do
      for bad <- [%{"type" => "paragraph"}, "<p>html</p>"] do
        assert {:error, message} = Content.clean(bad, 1)
        assert message =~ "could not be read"
      end
    end

    test "drops empty pieces of text" do
      input = doc([para([text("", nil), text("a", nil), %{"type" => "text"}])])

      assert {:ok, %{"content" => [%{"content" => [%{"text" => "a"}]}]}} =
               Content.clean(input, 1)
    end

    test "puts text sitting straight in a table cell into a paragraph" do
      input =
        doc([
          %{
            "type" => "table",
            "content" => [
              %{
                "type" => "tableRow",
                "content" => [%{"type" => "tableCell", "content" => [text("cell", nil)]}]
              }
            ]
          }
        ])

      assert {:ok, %{"content" => [table]}} = Content.clean(input, 1)

      assert %{
               "type" => "table",
               "content" => [
                 %{
                   "type" => "tableRow",
                   "content" => [
                     %{
                       "type" => "tableCell",
                       "content" => [%{"type" => "paragraph", "content" => [%{"text" => "cell"}]}]
                     }
                   ]
                 }
               ]
             } = table
    end

    test "a heading level outside 1 to 3 is brought into range" do
      for {given, kept} <- [{5, 3}, {0, 1}, {"2", 2}, {nil, 1}] do
        input =
          doc([
            %{"type" => "heading", "attrs" => %{"level" => given}, "content" => [text("H", nil)]}
          ])

        assert {:ok, %{"content" => [heading]}} = Content.clean(input, 1)
        assert heading["attrs"]["level"] == kept
      end
    end

    test "a block inside a paragraph is lifted out next to it" do
      input = doc([para([text("before", nil), p("inner"), text("after", nil)])])

      assert {:ok, %{"content" => blocks}} = Content.clean(input, 1)

      assert Enum.map(blocks, fn b -> {b["type"], Enum.map(b["content"], & &1["text"])} end) == [
               {"paragraph", ["before"]},
               {"paragraph", ["inner"]},
               {"paragraph", ["after"]}
             ]
    end

    test "a colour must be hex and a font one of the three offered, or it is dropped" do
      bad_colour = doc([p("x", [%{"type" => "textStyle", "attrs" => %{"color" => "red;x"}}])])
      good = doc([p("x", [%{"type" => "textStyle", "attrs" => %{"color" => "#ff0000"}}])])
      bad_font = doc([p("x", [%{"type" => "textStyle", "attrs" => %{"fontFamily" => "Comic"}}])])

      assert {:ok, %{"content" => [%{"content" => [%{"marks" => marks}]}]}} =
               Content.clean(good, 1)

      assert [%{"type" => "textStyle", "attrs" => %{"color" => "#ff0000"}}] = marks

      for bad <- [bad_colour, bad_font] do
        assert {:ok, %{"content" => [%{"content" => [piece]}]}} = Content.clean(bad, 1)
        refute Map.has_key?(piece, "marks")
      end
    end

    test "every font in the menu is kept, including the three older notes use" do
      keys = Enum.map(NotepadWeb.NotesLive.Doc.font_options(), &elem(&1, 0))
      assert length(keys) == 8
      assert Enum.sort(keys) == Enum.sort(Content.fonts())

      for key <- ~w(sans serif mono lato quicksand carlito caladea times) do
        font = doc([p("x", [%{"type" => "textStyle", "attrs" => %{"fontFamily" => key}}])])

        assert {:ok, %{"content" => [%{"content" => [%{"marks" => [mark]}]}]}} =
                 Content.clean(font, 1)

        assert mark["attrs"] == %{"fontFamily" => key}
      end
    end

    test "an image must be one of this note's own" do
      own = doc([%{"type" => "image", "attrs" => %{"src" => "/notes/7/assets/3"}}])
      other = doc([%{"type" => "image", "attrs" => %{"src" => "/notes/8/assets/3"}}])
      outside = doc([%{"type" => "image", "attrs" => %{"src" => "https://example.com/a.png"}}])

      assert {:ok, %{"content" => [%{"type" => "image"}]}} = Content.clean(own, 7)
      assert {:error, message} = Content.clean(other, 7)
      assert message =~ "belongs to another note"
      assert {:ok, empty} = Content.clean(outside, 7)
      assert empty == %{"type" => "doc"}
      assert {:error, _} = Content.clean(own, nil)
    end

    test "refuses documents nested too deeply, saying so" do
      deep =
        Enum.reduce(1..40, p("x"), fn _, inner ->
          %{"type" => "blockquote", "content" => [inner]}
        end)

      assert {:error, message} = Content.clean(doc([deep]), 1)
      assert message =~ "nested more than 24 levels"
    end

    test "refuses a document that is too long, giving its size" do
      long = doc([p(String.duplicate("a", Content.max_bytes() + 10))])

      assert {:error, message} = Content.clean(long, 1)
      assert message =~ "too long to save"
      assert message =~ "the limit is 2 MB"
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

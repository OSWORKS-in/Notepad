defmodule NotepadWeb.NotesLive.DocPanelTest do
  use ExUnit.Case, async: true

  alias NotepadWeb.NotesLive.{Doc, Panel}

  doctest NotepadWeb.NotesLive.Doc
  doctest NotepadWeb.NotesLive.Panel

  defp html(doc), do: doc |> Doc.to_html() |> Phoenix.HTML.safe_to_string()

  defp text(t, marks \\ []), do: %{"type" => "text", "text" => t, "marks" => marks}

  test "escapes text and attribute values" do
    doc = %{
      "type" => "doc",
      "content" => [
        %{
          "type" => "paragraph",
          "content" => [
            text("<script>alert(1)</script>"),
            text("x", [%{"type" => "textStyle", "attrs" => %{"color" => "\"><img onerror=1>"}}])
          ]
        }
      ]
    }

    out = html(doc)
    refute out =~ "<script>"
    refute out =~ "<img"
    assert out =~ "&lt;script&gt;"
  end

  test "draws formatting the editor reads back" do
    doc = %{
      "type" => "doc",
      "content" => [
        %{"type" => "heading", "attrs" => %{"level" => 2}, "content" => [text("Plan")]},
        %{
          "type" => "taskList",
          "content" => [
            %{
              "type" => "taskItem",
              "attrs" => %{"checked" => true},
              "content" => [%{"type" => "paragraph", "content" => [text("Milk")]}]
            }
          ]
        },
        %{"type" => "paragraph", "content" => [text("bold", [%{"type" => "bold"}])]}
      ]
    }

    out = html(doc)
    assert out =~ "<h2>Plan</h2>"
    assert out =~ ~s(data-type="taskList")
    assert out =~ ~s(data-checked="true")
    assert out =~ "<strong>bold</strong>"
  end

  test "a note from before formatting is drawn from its text" do
    assert Doc.to_html(nil, "one\ntwo") |> Phoenix.HTML.safe_to_string() ==
             "<p>one</p><p>two</p>"
  end

  test "line_diff marks added and removed lines" do
    assert [{:del, "b"}, {:ins, "c"}] =
             Panel.line_diff("b", "c") |> Enum.reject(&match?({:eq, _}, &1))
  end
end

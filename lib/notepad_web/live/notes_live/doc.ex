defmodule NotepadWeb.NotesLive.Doc do
  @moduledoc """
  Draws a note's formatted text (`Notepad.Notes.Content`) as HTML: in the
  editor when a note is opened, and read-only in the version history.

  The HTML is built here as one string with no whitespace between tags, since
  the editor shows the spaces in a note as typed (`white-space: pre-wrap`).
  Every piece of text and every attribute value is escaped, and only the
  attributes `Content.clean/2` lets through are written, so nothing in a note
  can become markup. The editor's script (`assets/js/editor/`) reads the
  same structure back.
  """

  alias Notepad.Notes.Content

  # Each font choice: its key (stored in notes), its name in the menu, and
  # its CSS font list. The files are bundled in priv/static/fonts, so a note
  # looks the same on every computer. The editor's script has the same lists.
  @font_options [
    {"sans", "Noto Sans", "'Noto Sans', ui-sans-serif, system-ui, sans-serif"},
    {"serif", "Noto Serif", "'Noto Serif', Georgia, serif"},
    {"mono", "Noto Sans Mono", "'Noto Sans Mono', ui-monospace, monospace"},
    {"lato", "Lato", "Lato, 'Noto Sans', sans-serif"},
    {"quicksand", "Quicksand", "Quicksand, 'Noto Sans', sans-serif"},
    {"carlito", "Carlito", "Carlito, Calibri, 'Noto Sans', sans-serif"},
    {"caladea", "Caladea", "Caladea, Cambria, 'Noto Serif', serif"},
    {"times", "Liberation Serif", "'Liberation Serif', 'Times New Roman', Times, serif"}
  ]

  @fonts Map.new(@font_options, fn {key, _label, css} -> {key, css} end)

  @doc "The CSS font list for each font choice; the editor uses the same lists."
  def fonts, do: @fonts

  @doc "The font choices in menu order, as `{key, label, css}`."
  def font_options, do: @font_options

  @doc """
  The note as HTML, ready to put in a template. Notes written before
  formatting existed (`content` nil) are drawn from their plain text.

      iex> NotepadWeb.NotesLive.Doc.to_html(nil, "a < b") |> Phoenix.HTML.safe_to_string()
      "<p>a &lt; b</p>"
  """
  @spec to_html(map() | nil, String.t() | nil) :: Phoenix.HTML.safe()
  def to_html(content, body \\ "")

  def to_html(nil, body), do: to_html(Content.from_text(body), nil)

  def to_html(%{"content" => blocks}, _body) when is_list(blocks) and blocks != [] do
    {:safe, Enum.map(blocks, &block/1)}
  end

  def to_html(_doc, _body), do: {:safe, "<p><br></p>"}

  defp block(%{"type" => "paragraph"} = n), do: ["<p", block_attrs(n), ">", inline(n), "</p>"]

  defp block(%{"type" => "heading"} = n) do
    tag = "h#{level(n)}"
    ["<", tag, block_attrs(n), ">", inline(n), "</", tag, ">"]
  end

  defp block(%{"type" => "blockquote"} = n), do: ["<blockquote>", blocks(n), "</blockquote>"]

  defp block(%{"type" => "codeBlock"} = n) do
    text =
      n
      |> children()
      |> Enum.map(fn
        %{"type" => "text", "text" => t} -> escape(t)
        %{"type" => "hardBreak"} -> "\n"
        _ -> ""
      end)

    ["<pre>", text, "</pre>"]
  end

  defp block(%{"type" => "bulletList"} = n), do: ["<ul>", items(n), "</ul>"]

  defp block(%{"type" => "orderedList"} = n) do
    start =
      case get_in(n, ["attrs", "start"]) do
        s when is_integer(s) and s > 1 -> [" start=\"", Integer.to_string(s), "\""]
        _ -> ""
      end

    ["<ol", start, ">", items(n), "</ol>"]
  end

  defp block(%{"type" => "taskList"} = n), do: ["<ul data-type=\"taskList\">", items(n), "</ul>"]

  defp block(%{"type" => "table"} = n) do
    rows =
      for row <- children(n) do
        cells =
          for cell <- children(row) do
            tag = if cell["type"] == "tableHeader", do: "th", else: "td"
            ["<", tag, ">", flow(cell), "</", tag, ">"]
          end

        ["<tr>", cells, "</tr>"]
      end

    ["<table><tbody>", rows, "</tbody></table>"]
  end

  defp block(%{"type" => "image", "attrs" => %{"src" => src} = attrs}) do
    ["<img src=\"", escape(src), "\" alt=\"", escape(attrs["alt"] || ""), "\">"]
  end

  defp block(%{"type" => "horizontalRule"}), do: "<hr>"
  defp block(_), do: ""

  defp blocks(n) do
    case children(n) do
      [] -> "<p><br></p>"
      list -> Enum.map(list, &block/1)
    end
  end

  # A list item or table cell holding one plain paragraph is drawn without the
  # <p>, the way the browser's own list and table editing leaves it.
  defp flow(n) do
    case children(n) do
      [] -> "<br>"
      [%{"type" => "paragraph"} = p] when not is_map_key(p, "attrs") -> inline(p)
      list -> Enum.map(list, &block/1)
    end
  end

  defp items(n) do
    for item <- children(n) do
      checked =
        if item["type"] == "taskItem",
          do: [" data-checked=\"", to_string(get_in(item, ["attrs", "checked"]) == true), "\""],
          else: ""

      ["<li", checked, ">", flow(item), "</li>"]
    end
  end

  defp level(n) do
    case get_in(n, ["attrs", "level"]) do
      l when l in [1, 2, 3] -> l
      _ -> 1
    end
  end

  defp block_attrs(n) do
    attrs = n["attrs"] || %{}

    align =
      if attrs["textAlign"] in ~w(center right justify),
        do: [" style=\"text-align:", attrs["textAlign"], "\""],
        else: ""

    indent =
      case attrs["indent"] do
        i when is_integer(i) and i in 1..6 -> [" data-indent=\"", Integer.to_string(i), "\""]
        _ -> ""
      end

    [align, indent]
  end

  defp inline(n) do
    case children(n) do
      [] -> "<br>"
      list -> list |> Enum.map(&inline_node/1) |> trailing_break(list)
    end
  end

  # A line break at the very end of a block needs a second one to show.
  defp trailing_break(html, list) do
    if match?(%{"type" => "hardBreak"}, List.last(list)), do: [html, "<br>"], else: html
  end

  defp inline_node(%{"type" => "hardBreak"}), do: "<br>"

  defp inline_node(%{"type" => "text", "text" => text} = n) do
    Enum.reduce(n["marks"] || [], escape(text), &wrap/2)
  end

  defp inline_node(_), do: ""

  defp wrap(%{"type" => "bold"}, html), do: ["<strong>", html, "</strong>"]
  defp wrap(%{"type" => "italic"}, html), do: ["<em>", html, "</em>"]
  defp wrap(%{"type" => "underline"}, html), do: ["<u>", html, "</u>"]
  defp wrap(%{"type" => "strike"}, html), do: ["<s>", html, "</s>"]
  defp wrap(%{"type" => "code"}, html), do: ["<code>", html, "</code>"]

  defp wrap(%{"type" => "highlight", "attrs" => %{"color" => color}}, html) do
    if hex?(color),
      do: ["<mark style=\"background-color:", color, "\">", html, "</mark>"],
      else: html
  end

  defp wrap(%{"type" => "textStyle", "attrs" => attrs}, html) do
    style =
      [
        hex?(attrs["color"]) && ["color:", attrs["color"]],
        Map.has_key?(@fonts, attrs["fontFamily"]) && ["font-family:", @fonts[attrs["fontFamily"]]]
      ]
      |> Enum.filter(& &1)
      |> Enum.intersperse(";")

    if style == [], do: html, else: ["<span style=\"", style, "\">", html, "</span>"]
  end

  defp wrap(_mark, html), do: html

  defp hex?(color), do: is_binary(color) and color =~ ~r/\A#[0-9a-fA-F]{6}\z/

  defp children(%{"content" => list}) when is_list(list), do: list
  defp children(_), do: []

  defp escape(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
end

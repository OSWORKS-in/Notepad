defmodule NotepadWeb.Plugs.ThemeTest do
  use NotepadWeb.ConnCase, async: true

  alias NotepadWeb.Plugs.Theme

  describe "normalize/1" do
    test "keeps the three known themes" do
      assert Theme.normalize("light") == "light"
      assert Theme.normalize("dark") == "dark"
      assert Theme.normalize("system") == "system"
    end

    test "turns anything else into system" do
      assert Theme.normalize(nil) == "system"
      assert Theme.normalize("") == "system"
      assert Theme.normalize("DARK") == "system"
      assert Theme.normalize("<script>") == "system"
    end
  end

  describe "root layout" do
    test "with no cookie, follows the system", %{conn: conn} do
      html = conn |> get(~p"/setup") |> html_response(200)
      root = html_root(html)

      assert LazyHTML.attribute(root, "data-theme") == ["system"]
      refute dark?(root)
    end

    test "renders the dark class from the cookie, before any JS runs", %{conn: conn} do
      html = conn |> put_req_cookie("np_theme", "dark") |> get(~p"/setup") |> html_response(200)
      root = html_root(html)

      assert LazyHTML.attribute(root, "data-theme") == ["dark"]
      assert dark?(root)
    end

    test "renders light from the cookie", %{conn: conn} do
      html = conn |> put_req_cookie("np_theme", "light") |> get(~p"/setup") |> html_response(200)
      root = html_root(html)

      assert LazyHTML.attribute(root, "data-theme") == ["light"]
      refute dark?(root)
    end

    test "ignores a cookie with an unknown value", %{conn: conn} do
      html = conn |> put_req_cookie("np_theme", "neon") |> get(~p"/setup") |> html_response(200)

      assert LazyHTML.attribute(html_root(html), "data-theme") == ["system"]
    end
  end

  defp html_root(html), do: html |> LazyHTML.from_document() |> LazyHTML.query("html")

  defp dark?(root) do
    root |> LazyHTML.attribute("class") |> Enum.any?(&(&1 =~ ~r/\bdark\b/))
  end
end

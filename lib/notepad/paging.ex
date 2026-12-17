defmodule Notepad.Paging do
  @moduledoc "Offset paging used by the note list and the activity log."
  import Ecto.Query
  alias Notepad.Repo

  @type page(entry) :: %{
          entries: [entry],
          page: pos_integer(),
          per_page: pos_integer(),
          total_count: non_neg_integer(),
          total_pages: pos_integer()
        }

  @doc "Counts `count_query` and loads one page of `query`."
  @spec paginate(Ecto.Queryable.t(), Ecto.Queryable.t(), term(), pos_integer()) :: page(term())
  def paginate(query, count_query, page, per_page) do
    total_count = Repo.aggregate(count_query, :count)
    total_pages = max(1, div(total_count + per_page - 1, per_page))
    page = page |> to_page() |> min(total_pages)

    entries =
      query
      |> limit(^per_page)
      |> offset(^((page - 1) * per_page))
      |> Repo.all()

    %{
      entries: entries,
      page: page,
      per_page: per_page,
      total_count: total_count,
      total_pages: total_pages
    }
  end

  @doc "Turns user input into a page number of at least 1."
  @spec to_page(term()) :: pos_integer()
  def to_page(n) when is_integer(n) and n > 0, do: n

  def to_page(s) when is_binary(s) do
    case Integer.parse(s) do
      {n, ""} when n > 0 -> n
      _ -> 1
    end
  end

  def to_page(_), do: 1
end

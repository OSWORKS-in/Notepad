# Load-test data for AT-13: `mix run priv/repo/load_test_seed.exs` (10,000 notes),
# or `COUNT=50000 mix run priv/repo/load_test_seed.exs`. See Notepad.LoadTest.
count = String.to_integer(System.get_env("COUNT", "10000"))

case Notepad.LoadTest.seed(count) do
  {:ok, n} -> IO.puts("inserted #{n} notes")
  {:error, :no_users} -> Mix.raise("no users yet: create the Admin in the app first")
end

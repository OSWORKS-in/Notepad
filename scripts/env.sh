# Source this file: `. scripts/env.sh`
# Puts the Elixir/Erlang versions on PATH: Elixir 1.19 (required by ElixirKit) and OTP 27 (as in Debian 13),
# using asdf install directories directly (no reliance on asdf shims).
_elixir="${NOTEPAD_ELIXIR_HOME:-$HOME/.asdf/installs/elixir/1.19.5-otp-27}"
_erlang="${NOTEPAD_ERLANG_HOME:-$HOME/.asdf/installs/erlang/27.3.4.8}"
if [ -x "$_elixir/bin/elixir" ] && [ -x "$_erlang/bin/erl" ]; then
  export PATH="$_elixir/bin:$_erlang/bin:$PATH"
fi
unset _elixir _erlang

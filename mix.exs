defmodule Notepad.MixProject do
  use Mix.Project

  def project do
    [
      app: :notepad,
      version: "0.7.0",
      # ElixirKit needs Elixir 1.19 (the SRS minimum is 1.16).
      elixir: "~> 1.19",
      # The Repo adapter is chosen at compile time (NOTEPAD_DB), so each database
      # gets its own build folder and switching never mixes the two.
      build_path: build_path(),
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader],
      releases: releases()
    ]
  end

  defp build_path do
    case System.get_env("NOTEPAD_DB", "sqlite") do
      "postgres" -> "_build/postgres"
      _ -> "_build"
    end
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Notepad.Application, []},
      extra_applications: [:logger, :runtime_tools, :xmerl]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:phoenix, "~> 1.8.15"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      {:ecto_sqlite3, ">= 0.0.0"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.2.0"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.5", runtime: Mix.env() == :dev},
      {:heroicons,
       github: "tailwindlabs/heroicons",
       tag: "v2.2.0",
       sparse: "optimized",
       app: false,
       compile: false,
       depth: 1},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:jason, "~> 1.2"},
      {:bandit, "~> 1.5"},
      {:postgrex, ">= 0.0.0"},
      {:bcrypt_elixir, "~> 3.2"},
      {:nimble_csv, "~> 1.2"},
      {:req, "~> 0.5"},
      {:elixirkit, github: "livebook-dev/elixirkit"}
    ]
  end

  # The desktop release bundles ERTS so the .deb needs no Erlang packages.
  defp releases do
    [
      notepad: [
        include_executables_for: [:unix, :windows],
        include_erts: true,
        strip_beams: true,
        # On macOS, sign every native file of the release (the Erlang VM and the
        # NIFs): ad hoc by default, or with APPLE_SIGNING_IDENTITY. Does nothing
        # on Linux and Windows. See docs/macos-build.md.
        # The PDF tool (src-tauri/pdf) goes into bin/ before signing, so macOS
        # signs it with the rest.
        steps: [
          :assemble,
          &copy_pdf_tool/1,
          &copy_vc_runtime/1,
          &ElixirKit.Release.codesign/1
        ],
        entitlements: Path.join(__DIR__, "src-tauri/App.entitlements")
      ]
    ]
  end

  # Copies the PDF export tool, built by `cargo build --release -p
  # osnotepad-pdf`, into the release's bin/. Without it the release still
  # works; only PDF export says it is not available.
  defp copy_pdf_tool(release) do
    exe = if match?({:win32, _}, :os.type()), do: ".exe", else: ""
    source = Path.join(__DIR__, "src-tauri/target/release/osnotepad-pdf" <> exe)
    target = Path.join([release.path, "bin", "osnotepad-pdf" <> exe])

    if File.exists?(source) do
      File.cp!(source, target)
      File.chmod!(target, 0o755)
    else
      Mix.shell().info([
        :yellow,
        "* PDF tool not found at #{source}; this release cannot export PDF files.",
        :reset
      ])
    end

    release
  end

  # On Windows, the Erlang VM, the native libraries and the PDF tool need
  # Microsoft's Visual C++ runtime, which is not part of Windows. Copies it
  # beside the programs, where Windows looks first, so OSNotepad also starts on
  # a PC that does not have it. See docs/windows-build.md.
  @vc_runtime ~w(vcruntime140.dll vcruntime140_1.dll msvcp140.dll)

  defp copy_vc_runtime(release) do
    if match?({:win32, _}, :os.type()) do
      source = vc_runtime_dir()

      for bin <- ["bin", "erts-#{release.erts_version}/bin"], file <- @vc_runtime do
        File.cp!(Path.join(source, file), Path.join([release.path, bin, file]))
      end
    end

    release
  end

  # The copy that Visual Studio has for shipping with apps. Its C++ build
  # environment, which scripts/build-windows.ps1 loads, says where it is.
  defp vc_runtime_dir do
    redist = "VCToolsRedistDir" |> System.get_env("") |> String.replace("\\", "/")
    complete? = fn dir -> Enum.all?(@vc_runtime, &File.regular?(Path.join(dir, &1))) end

    "#{redist}/x64/Microsoft.VC*.CRT"
    |> Path.wildcard()
    |> Enum.find(complete?) ||
      Mix.raise(
        "Microsoft's Visual C++ runtime was not found, and without it OSNotepad does not " <>
          "start on every PC. Build with scripts\\build-windows.ps1, and install Visual " <>
          "Studio Build Tools with \"Desktop development with C++\"."
      )
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "ecto.setup", "assets.setup", "assets.build"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": ["compile", "tailwind notepad", "esbuild notepad"],
      "assets.deploy": [
        "tailwind notepad --minify",
        "esbuild notepad --minify",
        "phx.digest"
      ],
      precommit: ["compile --warnings-as-errors", "deps.unlock --unused", "format", "test"]
    ]
  end
end

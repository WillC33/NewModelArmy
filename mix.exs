defmodule NewModelArmy.MixProject do
  use Mix.Project

  @version "0.2.0"
  @source_url "https://github.com/WillC33/new_model_army"

  def project do
    [
      app: :new_model_army,
      version: @version,
      elixir: "~> 1.14",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description: description(),
      package: package(),
      docs: docs(),
      name: "New Model Army",
      source_url: @source_url
    ]
  end

  def application do
    [
      extra_applications: [:logger, :crypto]
    ]
  end

  defp deps do
    [
      # HTTP — direct socket control, no middleware overhead
      {:mint, "~> 1.6"},
      # TLS CA certs for Mint HTTPS
      {:castore, "~> 1.0"},

      # Connection pooling for HTTP/1.1, Port and NIF backends
      {:nimble_pool, "~> 1.1"},

      # JSON
      {:jason, "~> 1.4"},

      # ML — routing layer only, not on the serving hot path
      {:bumblebee, "~> 0.6"},
      {:nx, "~> 0.9"},
      {:exla, "~> 0.9"},

      # Route cache
      {:cachex, "~> 3.6"},

      # CSV parsing for category store
      {:nimble_csv, "~> 1.2"},

      # Docs
      {:ex_doc, "~> 0.34", only: :dev, runtime: false}
    ]
  end

  defp description do
    "The modular Elixir LLM toolkit. Composable serving, intelligent routing, backend-agnostic."
  end

  defp package do
    [
      licenses: ["BSD-3-Clause"],
      links: %{"GitHub" => @source_url},
      files: ~w(lib priv .formatter.exs mix.exs README.md LICENCE)
    ]
  end

  defp docs do
    [
      main: "NewModelArmy",
      extras: ["README.md"]
    ]
  end
end


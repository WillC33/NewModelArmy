defmodule NewModelArmy.MixProject do
  use Mix.Project

  @version "0.1.0"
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
      extra_applications: [:logger]
    ]
  end

  defp deps do
    [
      {:nx, "~> 0.10"},
      {:exla, "~> 0.10"},
      {:bumblebee, "~> 0.6"},
      {:nimble_csv, "~> 1.2"},
      {:cachex, "~> 3.6"},
      {:ex_doc, "~> 0.30", only: :dev, runtime: false}
    ]
  end

  defp description do
    "A toolkit for ML infrastructure in Elixir. Intelligent routing to reduce model spend and compute costs."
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

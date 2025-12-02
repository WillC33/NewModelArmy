defmodule NewModelArmy do
  use Supervisor
  require Logger

  @moduledoc """
  New Model Army — a toolkit for ML infrastructure in Elixir.

  Reduce model spend and compute costs through intelligent routing. Rather than
  sending every request to your largest (most expensive) model, route simple
  queries to smaller, cheaper models while preserving quality for complex tasks.

  > #### Measure First {: .warning}
  >
  > Cost savings depend on your workload distribution and category definitions.
  > Benchmark before and after in your environment.

  ## Installation

      def deps do
        [
          {:new_model_army, "~> 0.1.0"}
        ]
      end

  ## Quick Start

      # Add to your supervision tree
      children = [
        {NewModelArmy, []}
      ]

      # Route a prompt
      {:ok, category, _scores} = NewModelArmy.ModelRouter.route("What is 2+2?")

      # Use the category to select your model
      model = case category do
        :quick -> "gpt-4o-mini"
        :complex -> "gpt-4o"
      end

  ## Custom Categories

  Define routing categories via CSV. Each category needs example prompts that
  represent the kind of queries it should match:

      children = [
        {NewModelArmy, categories: "priv/my_categories.csv"}
      ]

  CSV format — one example per line:

      category,example
      quick,What time is it?
      quick,Define photosynthesis
      quick,How do I boil an egg?
      complex,Compare and contrast the economic policies of...
      complex,Write a detailed analysis of...
      complex,Explain the implications of quantum entanglement

  More examples per category improves routing accuracy.

  ## How It Works

  1. Category examples are embedded using `sentence-transformers/all-MiniLM-L6-v2`
  2. Embeddings are averaged to create a centroid per category
  3. Incoming prompts are embedded and compared via cosine similarity
  4. Results are cached for 1 hour

  ## Options

    * `:categories` - Path to a CSV file defining routing categories.
      Defaults to built-in quick/complex categories.

  ## Next Steps

  See `NewModelArmy.ModelRouter` for the routing API, including runtime
  category reloading and score inspection.
  """

  @doc false
  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  @doc false
  def init(opts) do
    Logger.info("Starting New Model Army...")

    categories_path =
      case Keyword.get(opts, :categories) do
        nil ->
          Logger.info("Using default categories")
          :default

        path when is_binary(path) ->
          Logger.info("Loading categories from: #{path}")
          path

        :default ->
          :default
      end

    children = [
      {Cachex, name: :nma_router_cache},
      NewModelArmy.EmbeddingService,
      {NewModelArmy.CategoryStore, categories: categories_path}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end
end

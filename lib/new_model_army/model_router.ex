defmodule NewModelArmy.ModelRouter do
  use Supervisor
  require Logger

  alias NewModelArmy.Embeddings
  alias NewModelArmy.ModelRouter.CategoryStore

  @moduledoc """
  Route prompts to the right model tier — save money without sacrificing quality.
  This can also potentially be used as a first line defence to reject harmful or insecure requests.

  Add to your supervision tree to start the routing subsystem:

      children = [
        {NewModelArmy.ModelRouter, categories: "priv/categories.csv"}
      ]

  Or via config.exs:

      config :new_model_army, :router,
        categories: "priv/categories.csv"

      children = [NewModelArmy.ModelRouter]

  ## The Basics

      {:ok, category, scores} = NewModelArmy.ModelRouter.route("What is 2+2?")
      #=> {:ok, :quick, %{quick: 0.85, complex: 0.62}}

  That's it! The router returns:

    * `category` — the best match (`:quick`, `:complex`, or your custom categories)
    * `scores` — similarity scores for all categories (handy for debugging)

  ## Practical Example

      def ask_llm(prompt) do
        {:ok, category, _scores} = NewModelArmy.ModelRouter.route(prompt)

        model = case category do
          :quick -> "gpt-4o-mini"    # Fast and cheap
          :complex -> "gpt-4o"        # The big guns
        end

        YourLLMClient.complete(model, prompt)
      end

  ## Using Scores for Custom Logic

  Sometimes you want more control than just "pick the best":

      {:ok, _category, scores} = NewModelArmy.ModelRouter.route(prompt)

      cond do
        scores[:complex] > 0.7 -> call_gpt4(prompt)
        true -> call_gpt4_mini(prompt)
      end

  ## Caching

  Routes are cached for 1 hour — the same prompt won't be re-embedded.

  ## Error Handling

  If embedding fails (rare), you'll get `{:error, reason}`. Errors aren't cached.

      case NewModelArmy.ModelRouter.route(prompt) do
        {:ok, category, _scores} -> route_to_model(category, prompt)
        {:error, _reason} -> call_default_model(prompt)
      end

  See `NewModelArmy` for custom category configuration.
  """

  @cache_table :nma_router_cache
  @cache_ttl :timer.hours(1)

  # ── Supervisor ───────────────────────────────────────────────────────────────

  def start_link(opts \\ []) do
    config = Application.get_env(:new_model_army, :router, [])
    merged = Keyword.merge(config, opts)
    Supervisor.start_link(__MODULE__, merged, name: __MODULE__)
  end

  @impl true
  def init(opts) do
    categories = Keyword.get(opts, :categories, :default)

    children = [
      {Cachex, name: @cache_table},
      NewModelArmy.Embeddings,
      {CategoryStore, categories: categories}
    ]

    # rest_for_one — if Embeddings crashes, restart CategoryStore too
    # since it depends on embeddings being available
    Supervisor.init(children, strategy: :rest_for_one)
  end

  # ── Public API ───────────────────────────────────────────────────────────────

  @doc """
  Route a prompt to the best matching category.

  ## Examples

      iex> NewModelArmy.ModelRouter.route("What is 2+2?")
      {:ok, :quick, %{quick: 0.85, complex: 0.62}}

      iex> NewModelArmy.ModelRouter.route("Analyse the socioeconomic impacts of...")
      {:ok, :complex, %{complex: 0.82, quick: 0.41}}

  ## Return Value

    * `{:ok, category, scores}` — successful routing
    * `{:error, reason}` — embedding failed (rare)
  """
  @spec route(String.t()) :: {:ok, atom(), %{atom() => float()}} | {:error, term()}
  def route(prompt) when is_binary(prompt) do
    cache_key = {:route, prompt}

    case Cachex.get(@cache_table, cache_key) do
      {:ok, nil} ->
        prompt
        |> do_route()
        |> maybe_cache(cache_key)

      {:ok, cached} ->
        cached
    end
  end

  @doc """
  Reload categories from a CSV file at runtime. Clears the route cache.
  """
  @spec load_categories(String.t()) :: {:ok, [atom()]} | {:error, term()}
  def load_categories(csv_path) do
    Cachex.clear(@cache_table)
    CategoryStore.load_from_csv(csv_path)
  end

  # ── Private ──────────────────────────────────────────────────────────────────

  defp do_route(prompt) do
    with {:ok, prompt_emb} <- Embeddings.embed(prompt) do
      [{best, _} | _] = scores = score_categories(prompt_emb)
      {:ok, best, Map.new(scores)}
    else
      {:error, reason} -> {:error, reason}
    end
  end

  defp score_categories(prompt_emb) do
    CategoryStore.get_categories()
    |> Enum.map(&score_category(prompt_emb, &1))
    |> Enum.sort_by(&elem(&1, 1), :desc)
  end

  defp score_category(prompt_emb, {category, cat_emb}) do
    similarity = prompt_emb |> cosine_similarity(cat_emb) |> Nx.to_number()
    {category, similarity}
  end

  defp cosine_similarity(emb1, emb2) do
    Nx.divide(
      Nx.dot(emb1, emb2),
      Nx.multiply(Nx.LinAlg.norm(emb1), Nx.LinAlg.norm(emb2))
    )
  end

  defp maybe_cache({:ok, _, _} = result, cache_key) do
    Cachex.put(@cache_table, cache_key, result, ttl: @cache_ttl)
    result
  end

  defp maybe_cache(error, _cache_key), do: error
end

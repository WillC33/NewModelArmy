defmodule NewModelArmy.ModelRouter do
  require Logger

  @moduledoc """
  Route prompts to the right model tier — save money without sacrificing quality.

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

  @doc false
  def load_categories(csv_path) do
    Cachex.clear(@cache_table)
    NewModelArmy.CategoryStore.load_from_csv(csv_path)
  end

  ## Private Functions

  defp do_route(prompt) do
    with {:ok, prompt_emb} <- NewModelArmy.EmbeddingService.embed(prompt) do
      [{best, _} | _] = scores = score_categories(prompt_emb)
      {:ok, best, Map.new(scores)}
    else
      {:error, reason} -> {:error, reason}
    end
  end

  defp cosine_similarity(emb1, emb2) do
    norm1 = Nx.LinAlg.norm(emb1)
    norm2 = Nx.LinAlg.norm(emb2)
    dot_product = Nx.dot(emb1, emb2)
    magnitude = Nx.multiply(norm1, norm2)
    Nx.divide(dot_product, magnitude)
  end

  defp score_categories(prompt_emb) do
    NewModelArmy.CategoryStore.get_categories()
    |> Enum.map(&score_category(prompt_emb, &1))
    |> Enum.sort_by(&elem(&1, 1), :desc)
  end

  defp score_category(prompt_emb, {category, cat_emb}) do
    similarity = prompt_emb |> cosine_similarity(cat_emb) |> Nx.to_number()
    {category, similarity}
  end

  defp maybe_cache({:ok, _, _} = result, cache_key) do
    Cachex.put(@cache_table, cache_key, result, ttl: @cache_ttl)
    result
  end

  defp maybe_cache(error, _cache_key), do: error
end

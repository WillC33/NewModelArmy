defmodule NewModelArmy do
  @moduledoc """
  The modular Elixir LLM toolkit.

  NewModelArmy provides composable infrastructure for LLM workloads.
  Each subsystem is independent — start only what you need.

  ## Subsystems

  | Module | Purpose | Requires |
  |---|---|---|
  | `NewModelArmy.Router` | Semantic prompt routing | Bumblebee/Nx |
  | `NewModelArmy.Serving` | Local inference backend management | Mint, NimblePool |
  | `NewModelArmy.API` | Convenience wrapper (route + serve) | Router + Serving |

  ## Router only

  Classify prompts without any inference backend:

      children = [
        {NewModelArmy.Router, categories: "priv/categories.csv"}
      ]

      {:ok, :quick, _scores} = NewModelArmy.Router.route("What is 2+2?")

      # Use the category however you like — call any cloud API, local model, etc.
      model = if category == :quick, do: "mistral-small-latest", else: "mistral-large-latest"
      MyApp.MistralClient.complete(model, prompt)

  ## Serving only

  Manage local inference backends without routing:

      children = [
        {NewModelArmy.Serving, models: [
          %{name: :smollm,
            backend: NewModelArmy.Backends.VLLM,
            backend_opts: [url: "http://127.0.0.1:8000", model: "..."],
            pool_size: 2}
        ]}
      ]

      NewModelArmy.Serving.stream(:smollm, request, fn token ->
        IO.write(token)
        :ok
      end)

  ## Router + Serving via API

  Route then serve in one call:

      children = [
        {NewModelArmy.Router, categories: "priv/categories.csv"},
        {NewModelArmy.Serving, models: [...]}
      ]

      # Pool names must match category names for automatic dispatch
      NewModelArmy.API.ask_stream("Explain recursion", fn token ->
        IO.write(token)
        :ok
      end)

  ## Configuration

      config :new_model_army, :router,
        categories: "priv/categories.csv"

      config :new_model_army, :serving,
        models: [
          %{name: :quick,
            backend: NewModelArmy.Backends.Ollama,
            backend_opts: [url: "http://127.0.0.1:11434", model: "mistral-nemo"],
            pool_size: 1},
          %{name: :complex,
            backend: NewModelArmy.Backends.VLLM,
            backend_opts: [url: "http://127.0.0.1:8000", model: "llama3"],
            pool_size: 2}
        ]

  Inline opts passed at `start_link/1` always take precedence over `config.exs`.

  ## Cloud APIs

  NewModelArmy does not provide adapters for cloud APIs (OpenAI, Anthropic,
  Mistral). Use `NewModelArmy.Router` to classify prompts, then call your
  preferred HTTP client with the result.
  """
end


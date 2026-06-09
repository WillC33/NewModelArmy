defmodule NewModelArmy.Serving do
  @moduledoc """
  Supervisor for the local inference serving subsystem.

  Manages persistent connections to local inference backends (Ollama, vLLM).
  Each configured model gets its own connection pool. Requests are streamed
  directly to the caller with no intermediate processes.

  ## Protection

  Each pool has a `max_in_flight` limit enforced via an atomic ETS counter.
  Requests above the limit are shed immediately with `{:error, :overloaded}`
  — no queue, no blocking, no GenServer bottleneck. The caller should return
  a 503 with a `Retry-After` header.

  For async workloads that should queue rather than shed, use
  `NewModelArmy.Queue` (opt-in).

  ## Usage

      # In your application.ex
      children = [
        {NewModelArmy.Serving, models: [
          %{
            name: :smollm,
            backend: NewModelArmy.Backends.VLLM,
            backend_opts: [
              url: "http://127.0.0.1:8000",
              model: "HuggingFaceTB/SmolLM2-1.7B-Instruct"
            ],
            pool_size: 2,
            max_in_flight: 50
          }
        ]}
      ]

      # Or via config.exs
      # config :new_model_army, :serving, models: [...]
      children = [NewModelArmy.Serving]

  ## Streaming

      request = %{
        messages: [%{"role" => "user", "content" => "Hello"}],
        max_tokens: 200
      }

      case NewModelArmy.Serving.stream(:smollm, request, fn token ->
        IO.write(token)
        :ok
      end) do
        {:ok, metadata}          -> metadata
        {:error, :overloaded}    -> # return 503 + Retry-After
        {:error, :timeout}       -> # return 503
        {:error, reason}         -> # log and return 500
      end

  ## Pool size guidelines

    * Ollama — `1` (single-threaded)
    * vLLM   — `2–4` (continuous batching handles parallelism internally)

  ## max_in_flight guidelines

  Set to roughly `pool_size * expected_concurrency`. A value of `pool_size * 10`
  is a reasonable default for interactive workloads.
  """

  use Supervisor

  def start_link(opts \\ []) do
    config = Application.get_env(:new_model_army, :serving, [])
    merged = Keyword.merge(config, opts)
    Supervisor.start_link(__MODULE__, merged, name: __MODULE__)
  end

  @impl true
  def init(opts) do
    models = Keyword.get(opts, :models, [])

    children =
      [{Registry, keys: :unique, name: NewModelArmy.Serving.Registry}] ++
        pool_children(models)

    Supervisor.init(children, strategy: :one_for_one)
  end

  @doc """
  Stream a completion from the named model pool.

  Fires `on_token` once per token as it arrives. Returns `{:ok, metadata}`
  on completion.

  Returns `{:error, :overloaded}` immediately if the pool is above
  `max_in_flight` — the caller should respond with 503 + Retry-After.
  """
  @spec stream(atom(), map(), NewModelArmy.Backend.on_token()) ::
          {:ok, NewModelArmy.Backend.metadata()}
          | {:error, :overloaded}
          | {:error, :timeout}
          | {:error, term()}
  defdelegate stream(name, request, on_token), to: NewModelArmy.Serving.Pool

  # Private

  defp pool_children(models) do
    Enum.map(models, fn model ->
      {NewModelArmy.Serving.Pool,
       name: Map.fetch!(model, :name),
       backend: Map.fetch!(model, :backend),
       backend_opts: Map.get(model, :backend_opts, []),
       pool_size: Map.get(model, :pool_size, 1),
       max_in_flight: Map.get(model, :max_in_flight, Map.get(model, :pool_size, 1) * 10)}
    end)
  end
end

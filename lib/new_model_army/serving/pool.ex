defmodule NewModelArmy.Serving.Pool do
  @moduledoc false

  # Internal connection pool for a single named model.
  # Not part of the public API — use NewModelArmy.Serving.stream/3.
  #
  # Uses NimblePool for connection management. ETS atomic counter enforces
  # max_in_flight before checkout — requests above the limit are shed
  # immediately with {:error, :overloaded}. No GenServer bottleneck.
  #
  # Worker state: {backend, conn_state, consecutive_failures}
  # Pool uses NewModelArmy.Error to classify errors and decide pool actions.

  @behaviour NimblePool

  require Logger

  alias NewModelArmy.Error

  @checkout_timeout 30_000
  @stream_timeout 120_000
  @default_max_failures 3

  # ── Child Spec ────────────────────────────────────────────────────────────────

  @doc false
  def child_spec(opts) do
    name = Keyword.fetch!(opts, :name)

    %{
      id: {__MODULE__, name},
      start: {__MODULE__, :start_link, [opts]},
      type: :supervisor
    }
  end

  @doc false
  def start_link(opts) do
    {name, opts} = Keyword.pop!(opts, :name)
    {backend, opts} = Keyword.pop!(opts, :backend)
    {backend_opts, opts} = Keyword.pop(opts, :backend_opts, [])
    {pool_size, opts} = Keyword.pop(opts, :pool_size, 1)
    {max_in_flight, opts} = Keyword.pop(opts, :max_in_flight, pool_size * 10)
    {max_failures, _opts} = Keyword.pop(opts, :max_failures, @default_max_failures)

    :ets.new(table(name), [:named_table, :public, :set])
    :ets.insert(table(name), {:in_flight, 0})
    :ets.insert(table(name), {:max_in_flight, max_in_flight})

    NimblePool.start_link(
      worker: {__MODULE__, {backend, backend_opts, max_failures}},
      pool_size: pool_size,
      name: via(name),
      lazy: false
    )
  end

  # ── Public (internal to Serving) ─────────────────────────────────────────────

  @doc false
  def stream(name, request, on_token) do
    case acquire(name) do
      :ok ->
        result =
          NimblePool.checkout!(
            via(name),
            :checkout,
            fn _from, {backend, conn_state, failures} ->
              case backend.stream(conn_state, request, on_token) do
                {:ok, new_conn_state, metadata} ->
                  {{:ok, metadata}, {backend, new_conn_state, 0}}

                {:error, new_conn_state, reason} ->
                  classified = Error.classify(reason)
                  {{:error, classified}, {backend, new_conn_state, failures + 1}}
              end
            end,
            @checkout_timeout + @stream_timeout
          )

        release(name)
        result

      {:error, :overloaded} = error ->
        error
    end
  end

  # ── ETS Shedding ──────────────────────────────────────────────────────────────

  defp acquire(name) do
    max = :ets.lookup_element(table(name), :max_in_flight, 2)
    in_flight = :ets.update_counter(table(name), :in_flight, {2, 1})

    if in_flight > max do
      :ets.update_counter(table(name), :in_flight, {2, -1})
      {:error, :overloaded}
    else
      :ok
    end
  end

  defp release(name) do
    :ets.update_counter(table(name), :in_flight, {2, -1})
  end

  defp table(name), do: :"nma_pool_#{name}"
  defp via(name), do: {:via, Registry, {NewModelArmy.Serving.Registry, name}}

  # ── NimblePool Callbacks ──────────────────────────────────────────────────────

  @impl NimblePool
  def init_worker({backend, backend_opts, _max_failures} = pool_state) do
    {:ok, {backend, :disconnected, 0}, pool_state}
  end

  @impl NimblePool
  def handle_checkout(:checkout, _from, {backend, conn_state, failures}, pool_state) do
    {_backend, backend_opts, max_failures} = pool_state

    if failures >= max_failures do
      {:remove, :max_failures_exceeded, pool_state}
    else
      case ensure_connected(backend, conn_state, backend_opts) do
        {:ok, new_conn_state} ->
          {:ok, {backend, new_conn_state, failures}, {backend, new_conn_state, failures},
           pool_state}

        {:error, reason} ->
          {:remove, reason, pool_state}
      end
    end
  end

  defp ensure_connected(backend, :disconnected, backend_opts) do
    backend.connect(backend_opts)
  end

  defp ensure_connected(backend, conn_state, backend_opts) do
    if backend.healthy?(conn_state) do
      {:ok, conn_state}
    else
      backend.disconnect(conn_state)
      backend.connect(backend_opts)
    end
  end

  @impl NimblePool
  def handle_checkin({backend, new_conn_state, failures}, _from, _old, pool_state) do
    {_backend, _backend_opts, max_failures} = pool_state

    if failures >= max_failures do
      Logger.warning("#{inspect(backend)} exceeded max_failures on checkin, removing worker")
      :ok = backend.disconnect(new_conn_state)
      {:remove, :max_failures_exceeded, pool_state}
    else
      {:ok, {backend, new_conn_state, failures}, pool_state}
    end
  end

  @impl NimblePool
  def handle_info(msg, {backend, conn_state, failures} = worker_state) do
    case conn_state do
      %{conn: mint_conn} ->
        case Mint.HTTP.stream(mint_conn, msg) do
          {:ok, conn, _responses} ->
            {:ok, {backend, %{conn_state | conn: conn}, failures}}

          {:error, conn, _reason, _responses} ->
            {:ok, {backend, %{conn_state | conn: conn}, failures}}

          :unknown ->
            {:ok, worker_state}
        end

      _ ->
        {:ok, worker_state}
    end
  end

  @impl NimblePool
  def terminate_worker(reason, {backend, conn_state, _failures}, pool_state) do
    Logger.debug("Terminating #{inspect(backend)} worker: #{inspect(reason)}")
    backend.disconnect(conn_state)
    {:ok, pool_state}
  end

  # ── Private ───────────────────────────────────────────────────────────────────

  # For HTTP/1.1 backends, reconnect if the connection closed cleanly after
  # the previous request. For stateless backends (cloud APIs), this is a no-op.
  defp reconnect_if_needed(backend, conn_state, pool_state) do
    {_backend, backend_opts, _max_failures} = pool_state

    if backend.healthy?(conn_state) do
      {:ok, conn_state}
    else
      backend.disconnect(conn_state)

      case backend.connect(backend_opts) do
        {:ok, new_state} ->
          {:ok, new_state}

        {:error, reason} ->
          classified = Error.classify(reason)
          Logger.warning("#{inspect(backend)} reconnect failed: #{inspect(classified)}")
          {:error, classified}
      end
    end
  end
end

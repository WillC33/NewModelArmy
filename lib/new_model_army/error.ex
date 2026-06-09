defmodule NewModelArmy.Error do
  @moduledoc """
  Centralised error taxonomy for NewModelArmy.

  All backends, pool, and plug layers use this module to classify,
  handle, and format errors consistently.

  ## Error Types

    * `:unauthorized`           — invalid credentials, worker should be removed
    * `{:rate_limited, ms}`     — backend is rate limiting, retry after ms
    * `:server_error`           — transient backend error, increment failure count
    * `:connection_error`       — transport layer failure, increment failure count
    * `:overloaded`             — pool max_in_flight exceeded, shed immediately
    * `:timeout`                — request exceeded timeout
    * `:cancelled`              — client disconnected mid-stream
    * `{:unknown, term}`        — unclassified error

  ## Usage in backends

      # Classify a raw Mint error
      reason = NewModelArmy.Error.classify(mint_error)
      {:error, new_state, reason}

  ## Usage in pool

      case NewModelArmy.Error.pool_action(reason) do
        :remove        -> {:remove, reason, pool_state}
        :keep          -> {:ok, {backend, new_state}, pool_state}
        {:pause, ms}   -> # back off then checkin
      end

  ## Usage in Plug

      {status, headers, body} = NewModelArmy.Error.to_http(reason)
  """

  @type error_reason ::
          :unauthorized
          | {:rate_limited, non_neg_integer()}
          | :server_error
          | :connection_error
          | :overloaded
          | :timeout
          | :cancelled
          | {:unknown, term()}

  @type pool_action ::
          :remove
          | :keep
          | {:pause, non_neg_integer()}

  # ── Classification ────────────────────────────────────────────────────────────

  @doc """
  Classify a raw error into the NewModelArmy error taxonomy.

  Handles Mint transport/HTTP errors, HTTP status codes, and generic terms.

  ## Examples

      iex> NewModelArmy.Error.classify(%Mint.TransportError{reason: :econnrefused})
      :connection_error

      iex> NewModelArmy.Error.classify(%Mint.TransportError{reason: :timeout})
      :timeout

      iex> NewModelArmy.Error.classify(429)
      {:rate_limited, 5000}

      iex> NewModelArmy.Error.classify(401)
      :unauthorized
  """
  @spec classify(term()) :: error_reason()
  def classify(%Mint.TransportError{reason: reason}) do
    case reason do
      :timeout -> :timeout
      :closed -> :connection_error
      _ -> :connection_error
    end
  end

  def classify(%Mint.HTTPError{}) do
    :server_error
  end

  def classify(status) when is_integer(status) do
    case status do
      401 -> :unauthorized
      403 -> :unauthorized
      429 -> {:rate_limited, default_retry_after()}
      500 -> :server_error
      502 -> :server_error
      503 -> :server_error
      504 -> :server_error
      _ -> {:unknown, status}
    end
  end

  def classify({:rate_limited, ms}) when is_integer(ms), do: {:rate_limited, ms}
  def classify(:timeout), do: :timeout
  def classify(:cancelled), do: :cancelled
  def classify(:overloaded), do: :overloaded
  def classify(:unauthorized), do: :unauthorized
  def classify(:connection_error), do: :connection_error
  def classify(:server_error), do: :server_error
  def classify(other), do: {:unknown, other}

  # ── Pool Action ───────────────────────────────────────────────────────────────

  @doc """
  Determine what the pool should do with a worker after this error.

    * `:remove`       — remove the worker from the pool (it will be restarted)
    * `:keep`         — return the worker to the pool unchanged
    * `{:pause, ms}`  — return the worker but signal a back-off period

  ## Examples

      iex> NewModelArmy.Error.pool_action(:unauthorized)
      :remove

      iex> NewModelArmy.Error.pool_action({:rate_limited, 5000})
      {:pause, 5000}

      iex> NewModelArmy.Error.pool_action(:cancelled)
      :keep
  """
  @spec pool_action(error_reason()) :: pool_action()
  def pool_action(:unauthorized), do: :remove
  def pool_action(:connection_error), do: :remove
  def pool_action({:rate_limited, ms}), do: {:pause, ms}
  def pool_action(:server_error), do: :keep
  def pool_action(:timeout), do: :keep
  def pool_action(:cancelled), do: :keep
  def pool_action(:overloaded), do: :keep
  def pool_action({:unknown, _}), do: :keep

  # ── HTTP Response ─────────────────────────────────────────────────────────────

  @doc """
  Convert an error reason to an HTTP status code, headers, and body.

  Returns `{status, headers, body}` suitable for a Plug response.

  ## Examples

      iex> NewModelArmy.Error.to_http(:overloaded)
      {503, [{"retry-after", "5"}], ~s({"error":"overloaded"})}

      iex> NewModelArmy.Error.to_http(:unauthorized)
      {401, [], ~s({"error":"unauthorized"})}
  """
  @spec to_http(error_reason()) ::
          {non_neg_integer(), [{String.t(), String.t()}], String.t()}
  def to_http(:overloaded) do
    {503, [{"retry-after", "5"}], json_error("overloaded")}
  end

  def to_http({:rate_limited, ms}) do
    retry_after = ceil(ms / 1000) |> to_string()
    {429, [{"retry-after", retry_after}], json_error("rate_limited")}
  end

  def to_http(:timeout) do
    {503, [{"retry-after", "2"}], json_error("timeout")}
  end

  def to_http(:unauthorized) do
    {401, [], json_error("unauthorized")}
  end

  def to_http(:cancelled) do
    {499, [], json_error("cancelled")}
  end

  def to_http(:server_error) do
    {502, [], json_error("server_error")}
  end

  def to_http(:connection_error) do
    {502, [], json_error("connection_error")}
  end

  def to_http({:unknown, _}) do
    {500, [], json_error("internal_error")}
  end

  def to_http(_) do
    {500, [], json_error("internal_error")}
  end

  # ── Private ───────────────────────────────────────────────────────────────────

  defp json_error(message), do: ~s({"error":"#{message}"})

  defp default_retry_after, do: 5_000
end

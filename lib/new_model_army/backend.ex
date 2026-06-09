defmodule NewModelArmy.Backend do
  @moduledoc """
  Behaviour for inference backends.

  A backend knows how to open a connection to an inference server (or load a
  local model), stream tokens back to the caller, and clean up. Everything
  above this layer — pooling, routing, HTTP serving — is backend-agnostic.

  ## Connection Lifecycle

  The `conn` term is fully opaque to the pool. Each backend defines what a
  connection means for its transport:

    * HTTP backends  — a Mint connection wrapped in a state map
    * Port backends  — an open `Port`
    * NIF backends   — a NIF resource reference

  ## State Threading

  Mint connections are immutable — every operation returns an updated conn.
  `stream/3` therefore returns the updated state alongside the result so the
  pool can store the new conn without an extra call.

  ## Implementing a Backend

      defmodule MyBackend do
        @behaviour NewModelArmy.Backend

        @impl true
        def connect(url: url) do
          {:ok, %{url: url}}
        end

        @impl true
        def stream(state, request, on_token) do
          # call inference, fire on_token.(token) per chunk
          {:ok, state, %{completion_tokens: 42}}
        end

        @impl true
        def disconnect(_state), do: :ok

        @impl true
        def healthy?(state), do: reachable?(state)
      end

  ## Streaming Contract

  `on_token` is a 1-arity function. The backend calls it once per token as
  they arrive. Return `:ok` to continue or `{:error, reason}` to cancel —
  the backend should then return `{:error, state, :cancelled}`.

  NIF and Port backends bridge their native message-passing to this callback
  inside `stream/3`. The caller never sees the difference.
  """

  @type state :: term()

  @type request :: %{
          required(:messages) => [%{String.t() => String.t()}],
          optional(:model) => String.t(),
          optional(:prompt) => String.t(),
          optional(:temperature) => float(),
          optional(:max_tokens) => pos_integer()
        }

  @type token :: String.t()

  @type on_token :: (token() -> :ok | {:error, term()})

  @type metadata :: %{
          optional(:prompt_tokens) => non_neg_integer(),
          optional(:completion_tokens) => non_neg_integer(),
          optional(:duration_ms) => non_neg_integer()
        }

  @doc """
  Open a connection or initialise a local model.

  Called once per pool worker at startup. Returns the opaque `state` passed
  to all subsequent `stream/3` and `disconnect/1` calls for this worker.
  """
  @callback connect(opts :: keyword()) :: {:ok, state()} | {:error, term()}

  @doc """
  Stream a completion, firing `on_token` for each token as it arrives.

  Returns `{:ok, updated_state, metadata}` on success, or
  `{:error, updated_state, reason}` on failure. The updated state must
  always be returned so the pool can store the latest conn.
  """
  @callback stream(state(), request(), on_token()) ::
              {:ok, state(), metadata()} | {:error, state(), term()}

  @doc """
  Release the connection and free any associated resources.

  Called when a pool worker is terminated. Must not raise.
  """
  @callback disconnect(state()) :: :ok

  @doc """
  Return `true` if the connection is usable.

  Called by the pool before checkout. A backend returning `false` triggers
  worker restart.
  """
  @callback healthy?(state()) :: boolean()
end

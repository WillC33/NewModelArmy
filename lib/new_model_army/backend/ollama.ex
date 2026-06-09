defmodule NewModelArmy.Backends.Ollama do
  @moduledoc """
  Ollama backend using Mint in passive mode for direct HTTP/1.1 streaming.

  Connects to an Ollama server and streams completions via the `/api/chat`
  endpoint. Uses passive mode so socket data is received directly in the
  calling process, not the pool GenServer.

  ## Configuration

      %{
        name: :mistral,
        backend: NewModelArmy.Backends.Ollama,
        backend_opts: [
          url: "http://127.0.0.1:11434",
          model: "mistral-nemo:12b-instruct-2407-q3_K_M"
        ],
        pool_size: 1
      }
  """

  @behaviour NewModelArmy.Backend

  require Logger

  alias NewModelArmy.Error

  @default_port 11434
  @connect_timeout 5_000
  @recv_timeout 60_000
  @path "/api/chat"

  @impl true
  def connect(opts) do
    uri = opts |> Keyword.fetch!(:url) |> URI.parse()
    scheme = if uri.scheme == "https", do: :https, else: :http
    host = uri.host
    port = uri.port || @default_port
    transport_opts = build_transport_opts(scheme, Keyword.get(opts, :verify, :verify_peer))

    case Mint.HTTP.connect(scheme, host, port,
           timeout: @connect_timeout,
           transport_opts: transport_opts,
           mode: :passive
         ) do
      {:ok, conn} ->
        {:ok, %{conn: conn, model: Keyword.fetch!(opts, :model)}}

      {:error, reason} ->
        {:error, Error.classify(reason)}
    end
  end

  @impl true
  def disconnect(%{conn: conn}) do
    Mint.HTTP.close(conn)
    :ok
  end

  @impl true
  def healthy?(%{conn: conn}), do: Mint.HTTP.open?(conn)

  @impl true
  def stream(%{conn: conn, model: model} = state, request, on_token) do
    body = encode_request(request, model)
    headers = [{"content-type", "application/json"}, {"accept", "application/json"}]

    case Mint.HTTP.request(conn, "POST", @path, headers, body) do
      {:ok, conn, ref} ->
        recv_stream(%{state | conn: conn}, ref, on_token, %{})

      {:error, conn, reason} ->
        {:error, %{state | conn: conn}, Error.classify(reason)}
    end
  end

  # Private

  defp build_transport_opts(:http, _verify), do: []

  defp build_transport_opts(:https, :verify_peer) do
    [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      depth: 3,
      customize_hostname_check: [
        match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
      ]
    ]
  end

  defp build_transport_opts(:https, :verify_none) do
    Logger.warning("TLS verification disabled — do not use in production")
    [verify: :verify_none]
  end

  defp encode_request(request, model) do
    messages =
      case Map.get(request, :messages) do
        nil -> [%{"role" => "user", "content" => Map.fetch!(request, :prompt)}]
        msgs -> msgs
      end

    %{model: model, messages: messages, stream: true, options: encode_options(request)}
    |> Jason.encode!()
  end

  defp encode_options(request) do
    %{}
    |> maybe_put("temperature", Map.get(request, :temperature))
    |> maybe_put("num_predict", Map.get(request, :max_tokens))
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, val), do: Map.put(map, key, val)

  defp recv_stream(state, ref, on_token, metadata) do
    case Mint.HTTP.recv(state.conn, 0, @recv_timeout) do
      {:ok, conn, responses} ->
        handle_responses(%{state | conn: conn}, ref, responses, on_token, metadata)

      {:error, conn, reason, _responses} ->
        {:error, %{state | conn: conn}, Error.classify(reason)}
    end
  end

  defp handle_responses(state, ref, [{:done, ref} | _], _on_token, metadata) do
    {:ok, state, metadata}
  end

  defp handle_responses(state, ref, [], on_token, metadata) do
    recv_stream(state, ref, on_token, metadata)
  end

  defp handle_responses(state, ref, [{:data, ref, chunk} | rest], on_token, metadata) do
    case Jason.decode(chunk) do
      {:ok, %{"message" => %{"content" => token}, "done" => false}} ->
        case on_token.(token) do
          :ok ->
            handle_responses(state, ref, rest, on_token, metadata)

          {:error, _} ->
            Mint.HTTP.close(state.conn)
            {:error, state, :cancelled}
        end

      {:ok, %{"done" => true} = final} ->
        handle_responses(state, ref, rest, on_token, extract_metadata(final))

      _ ->
        handle_responses(state, ref, rest, on_token, metadata)
    end
  end

  defp handle_responses(state, ref, [_other | rest], on_token, metadata) do
    handle_responses(state, ref, rest, on_token, metadata)
  end

  defp extract_metadata(final) do
    %{
      prompt_tokens: Map.get(final, "prompt_eval_count", 0),
      completion_tokens: Map.get(final, "eval_count", 0),
      duration_ms:
        final
        |> Map.get("total_duration", 0)
        |> System.convert_time_unit(:nanosecond, :millisecond)
    }
  end
end


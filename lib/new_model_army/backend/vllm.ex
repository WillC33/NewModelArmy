defmodule NewModelArmy.Backends.VLLM do
  @moduledoc """
  vLLM backend using Mint in passive mode for direct HTTP/1.1 streaming.

  Connects to a vLLM server via the OpenAI-compatible
  `/v1/chat/completions` endpoint. Uses passive mode so socket messages
  go directly to the calling process, not the pool GenServer.

  ## Configuration

      %{
        name: :smollm,
        backend: NewModelArmy.Backends.VLLM,
        backend_opts: [
          url: "http://127.0.0.1:8000",
          model: "HuggingFaceTB/SmolLM2-1.7B-Instruct"
        ],
        pool_size: 2
      }

  ## TLS

  Certificate verification is enforced by default for HTTPS endpoints.
  Pass `verify: :verify_none` only for local development.
  """

  @behaviour NewModelArmy.Backend

  require Logger

  alias NewModelArmy.Error

  @default_port 8000
  @connect_timeout 5_000
  @recv_timeout 60_000
  @path "/v1/chat/completions"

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
           protocols: [:http1],
           mode: :passive
         ) do
      {:ok, conn} ->
        {:ok,
         %{
           conn: conn,
           model: Keyword.fetch!(opts, :model),
           api_key: Keyword.get(opts, :api_key)
         }}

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
    headers = build_headers(state)

    case Mint.HTTP.request(conn, "POST", @path, headers, body) do
      {:ok, conn, ref} ->
        recv_stream(%{state | conn: conn}, ref, on_token, %{}, "")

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

  defp build_headers(%{api_key: nil}) do
    [{"content-type", "application/json"}, {"accept", "text/event-stream"}]
  end

  defp build_headers(%{api_key: key}) do
    [
      {"content-type", "application/json"},
      {"accept", "text/event-stream"},
      {"authorization", "Bearer #{key}"}
    ]
  end

  defp encode_request(request, model) do
    messages =
      case Map.get(request, :messages) do
        nil -> [%{"role" => "user", "content" => Map.fetch!(request, :prompt)}]
        msgs -> msgs
      end

    %{
      model: model,
      messages: messages,
      stream: true,
      temperature: Map.get(request, :temperature, 0.7),
      max_tokens: Map.get(request, :max_tokens)
    }
    |> Map.reject(fn {_k, v} -> is_nil(v) end)
    |> Jason.encode!()
  end

  defp recv_stream(state, ref, on_token, metadata, buffer) do
    case Mint.HTTP.recv(state.conn, 0, @recv_timeout) do
      {:ok, conn, responses} ->
        handle_responses(%{state | conn: conn}, ref, responses, on_token, metadata, buffer)

      {:error, conn, reason, _responses} ->
        {:error, %{state | conn: conn}, Error.classify(reason)}
    end
  end

  defp handle_responses(state, ref, [{:done, ref} | _], _on_token, metadata, _buffer) do
    {:ok, state, metadata}
  end

  defp handle_responses(state, ref, [], on_token, metadata, buffer) do
    recv_stream(state, ref, on_token, metadata, buffer)
  end

  defp handle_responses(state, ref, [{:data, ref, chunk} | rest], on_token, metadata, buffer) do
    full = buffer <> chunk

    case parse_sse(full, on_token, metadata) do
      {:ok, new_metadata, remaining} ->
        handle_responses(state, ref, rest, on_token, new_metadata, remaining)

      {:cancelled, _} ->
        Mint.HTTP.close(state.conn)
        {:error, state, :cancelled}
    end
  end

  defp handle_responses(state, ref, [_other | rest], on_token, metadata, buffer) do
    handle_responses(state, ref, rest, on_token, metadata, buffer)
  end

  defp parse_sse(data, on_token, metadata) do
    lines = String.split(data, "\n")
    do_parse_sse(lines, on_token, metadata, "")
  end

  defp do_parse_sse([], _on_token, metadata, remaining) do
    {:ok, metadata, remaining}
  end

  defp do_parse_sse(["data: [DONE]" | _], _on_token, metadata, _remaining) do
    {:ok, metadata, ""}
  end

  defp do_parse_sse(["data: " <> json | rest], on_token, metadata, _remaining) do
    case decode_chunk(json) do
      {:token, token} ->
        case on_token.(token) do
          :ok -> do_parse_sse(rest, on_token, metadata, "")
          {:error, _} -> {:cancelled, metadata}
        end

      {:usage, usage} ->
        do_parse_sse(rest, on_token, Map.merge(metadata, usage), "")

      :skip ->
        do_parse_sse(rest, on_token, metadata, "")
    end
  end

  defp do_parse_sse([partial | []], _on_token, metadata, _remaining)
       when partial != "" do
    {:ok, metadata, partial}
  end

  defp do_parse_sse([_ | rest], on_token, metadata, remaining) do
    do_parse_sse(rest, on_token, metadata, remaining)
  end

  defp decode_chunk(json) do
    case Jason.decode(json) do
      {:ok, %{"choices" => [%{"delta" => %{"content" => token}} | _]}}
      when is_binary(token) and token != "" ->
        {:token, token}

      {:ok, %{"usage" => usage}} when not is_nil(usage) ->
        {:usage,
         %{
           prompt_tokens: Map.get(usage, "prompt_tokens", 0),
           completion_tokens: Map.get(usage, "completion_tokens", 0)
         }}

      _ ->
        :skip
    end
  end
end


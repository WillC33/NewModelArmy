# IEx test script for NewModelArmy backends
# Run with: iex -S mix
# Then: import_file("test_backends.exs")

defmodule BackendTest do
  @moduledoc """
  Minimal backend smoke tests — no pool, no supervision.
  Drives the backends directly to verify connectivity and streaming.

  Usage in IEx:

      # Test vLLM
      BackendTest.vllm("http://localhost:8000", "meta-llama/Meta-Llama-3-8B-Instruct")

      # Test Ollama
      BackendTest.ollama("http://localhost:11434", "llama3")

      # Custom prompt
      BackendTest.vllm("http://localhost:8000", "mistral", prompt: "What is 2+2?")
  """

  alias NewModelArmy.Backends.{VLLM, Ollama}

  @default_prompt "Say hello in exactly three words."

  def vllm(url, model, opts \\ []) do
    run(VLLM, [url: url, model: model], model, opts)
  end

  def ollama(url, model, opts \\ []) do
    run(Ollama, [url: url, model: model], model, opts)
  end

  defp run(backend, connect_opts, model, opts) do
    prompt = Keyword.get(opts, :prompt, @default_prompt)

    request = %{
      model: model,
      messages: [%{"role" => "user", "content" => prompt}],
      temperature: Keyword.get(opts, :temperature, 0.7),
      max_tokens: Keyword.get(opts, :max_tokens, 200)
    }

    IO.puts("\n── #{inspect(backend)} ──────────────────────────")
    IO.puts("  url:    #{connect_opts[:url]}")
    IO.puts("  model:  #{model}")
    IO.puts("  prompt: #{prompt}")
    IO.puts("  ────────────────────────────────────────────")
    IO.write("  ")

    started = System.monotonic_time(:millisecond)

    with {:ok, state} <- backend.connect(connect_opts) do
      on_token = fn token ->
        IO.write(token)
        :ok
      end

      result = backend.stream(state, request, on_token)
      elapsed = System.monotonic_time(:millisecond) - started

      IO.puts("\n  ────────────────────────────────────────────")

      case result do
        {:ok, state, metadata} ->
          IO.puts("  ✓ done in #{elapsed}ms")

          IO.puts(
            "  tokens: prompt=#{metadata[:prompt_tokens] || "?"}, completion=#{metadata[:completion_tokens] || "?"}"
          )

          backend.disconnect(state)
          {:ok, metadata}

        {:error, state, reason} ->
          IO.puts("  ✗ error: #{inspect(reason)}")
          backend.disconnect(state)
          {:error, reason}
      end
    else
      {:error, reason} ->
        IO.puts("  ✗ connect failed: #{inspect(reason)}")
        {:error, reason}
    end
  end
end

defmodule NewModelArmy.EmbeddingService do
  use GenServer
  require Logger

  @moduledoc false

  # Model configuration
  @model_repo "sentence-transformers/all-MiniLM-L6-v2"
  @batch_size 1
  @sequence_length 128
  @call_timeout 30_000

  ## Client API

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  def embed(text) when is_binary(text),
    do: GenServer.call(__MODULE__, {:embed, text}, @call_timeout)

  ## Server Callbacks

  @impl true
  def init(_opts) do
    Logger.info("Loading embedding model: #{@model_repo}")

    {:ok, model} = Bumblebee.load_model({:hf, @model_repo})
    {:ok, tokenizer} = Bumblebee.load_tokenizer({:hf, @model_repo})

    serving =
      Bumblebee.Text.text_embedding(model, tokenizer,
        output_attribute: :hidden_state,
        output_pool: :mean_pooling,
        compile: [batch_size: @batch_size, sequence_length: @sequence_length],
        defn_options: [compiler: EXLA]
      )

    Logger.info("Embedding model loaded successfully")
    {:ok, %{serving: serving}}
  end

  @impl true
  def handle_call({:embed, text}, _from, %{serving: serving} = state) do
    # In case this raises on some edge case, the default model reload is around 80MB so we will rescue to avoid having downtime
    try do
      %{embedding: tensor} = Nx.Serving.run(serving, text)
      {:reply, {:ok, tensor}, state}
    rescue
      e ->
        Logger.warning("Embedding generation failed: #{Exception.message(e)}")
        {:reply, {:error, Exception.message(e)}, state}
    end
  end
end

defmodule NewModelArmy.ModelRouter.CategoryStore do
  use GenServer
  require Logger

  alias NewModelArmy.Embeddings

  @moduledoc false

  @max_retries 3
  @retry_delay_ms 1_000

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  def get_categories, do: GenServer.call(__MODULE__, :get_categories)

  def load_from_csv(csv_path), do: GenServer.call(__MODULE__, {:load_csv, csv_path}, 60_000)

  @impl true
  def init(opts) do
    state = %{
      categories: %{},
      categories_path: opts |> Keyword.get(:categories, :default) |> resolve_categories_path(),
      retry_count: 0
    }

    {:ok, state, {:continue, :load_categories}}
  end

  @impl true
  def handle_continue(:load_categories, state) do
    case load_and_process_csv(state.categories_path) do
      {:ok, categories} ->
        Logger.info("CategoryStore initialised with: #{inspect(Map.keys(categories))}")
        {:noreply, %{state | categories: categories}}

      {:error, reason} when state.retry_count < @max_retries ->
        Logger.warning(
          "Failed to load categories (attempt #{state.retry_count + 1}/#{@max_retries}): #{reason}"
        )

        Process.sleep(@retry_delay_ms * (state.retry_count + 1))
        {:noreply, %{state | retry_count: state.retry_count + 1}, {:continue, :load_categories}}

      {:error, reason} ->
        Logger.error("Failed to load categories after #{@max_retries} attempts: #{reason}")
        {:stop, {:failed_to_load_categories, reason}, state}
    end
  end

  @impl true
  def handle_call(:get_categories, _from, state) do
    {:reply, state.categories, state}
  end

  @impl true
  def handle_call({:load_csv, csv_path}, _from, state) do
    case load_and_process_csv(csv_path) do
      {:ok, categories} ->
        {:reply, {:ok, Map.keys(categories)}, %{state | categories: categories}}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  defp resolve_categories_path(:default),
    do: Path.join(:code.priv_dir(:new_model_army), "default_categories.csv")

  defp resolve_categories_path(path) when is_binary(path), do: path

  defp load_and_process_csv(csv_path) do
    Logger.info("Loading categories from #{csv_path}")

    categories =
      csv_path
      |> File.stream!()
      |> NimbleCSV.RFC4180.parse_stream(skip_headers: true)
      |> Enum.group_by(
        fn [category, _example] -> String.to_atom(category) end,
        fn [_category, example] -> example end
      )
      |> Enum.map(&process_category/1)
      |> Map.new()

    {:ok, categories}
  rescue
    e -> {:error, Exception.message(e)}
  end

  defp process_category({category, examples}) do
    Logger.info("Processing #{category}: #{length(examples)} examples")

    avg_embedding =
      examples
      |> Enum.map(fn example ->
        {:ok, tensor} = Embeddings.embed(example)
        tensor
      end)
      |> Nx.stack()
      |> Nx.mean(axes: [0])

    {category, avg_embedding}
  end
end


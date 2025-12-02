defmodule NewModelArmyTest do
  use ExUnit.Case, async: false

  @moduletag :slow

  @default_csv_path Path.join(:code.priv_dir(:new_model_army), "default_categories.csv")

  setup_all do
    start_supervised!({NewModelArmy, []})
    :ok
  end

  describe "supervision tree" do
    test "starts all required processes" do
      assert Process.whereis(NewModelArmy.EmbeddingService) != nil
      assert Process.whereis(NewModelArmy.CategoryStore) != nil
    end
  end

  describe "CategoryStore with default categories" do
    setup do
      NewModelArmy.ModelRouter.load_categories(@default_csv_path)
      :ok
    end

    test "loads quick and complex categories" do
      categories = NewModelArmy.CategoryStore.get_categories()

      assert Map.has_key?(categories, :quick)
      assert Map.has_key?(categories, :complex)
      assert map_size(categories) == 2
    end

    test "category values are tensors" do
      categories = NewModelArmy.CategoryStore.get_categories()

      for {_name, tensor} <- categories do
        assert %Nx.Tensor{} = tensor
      end
    end
  end

  describe "CategoryStore with custom CSV" do
    setup do
      test_dir = Path.join(System.tmp_dir!(), "nma_test_#{:erlang.unique_integer([:positive])}")
      File.mkdir_p!(test_dir)

      on_exit(fn ->
        File.rm_rf!(test_dir)
        NewModelArmy.ModelRouter.load_categories(@default_csv_path)
      end)

      {:ok, test_dir: test_dir}
    end

    test "loads custom categories and routes correctly", %{test_dir: test_dir} do
      csv_path = Path.join(test_dir, "custom.csv")

      File.write!(csv_path, """
      category,example
      simple,Hello world
      simple,What is your name?
      simple,How are you?
      advanced,Write a comprehensive analysis of the topic
      advanced,Design a distributed system with failover
      advanced,Explain the philosophical implications
      """)

      {:ok, keys} = NewModelArmy.ModelRouter.load_categories(csv_path)

      assert :simple in keys
      assert :advanced in keys
      assert length(keys) == 2

      {:ok, category, scores} = NewModelArmy.ModelRouter.route("Hi there")

      assert category == :simple
      assert scores[:simple] > scores[:advanced]
    end

    test "returns error for missing file", %{test_dir: test_dir} do
      csv_path = Path.join(test_dir, "nonexistent.csv")

      {:error, reason} = NewModelArmy.ModelRouter.load_categories(csv_path)

      assert reason =~ "no such file" or reason =~ "enoent"
    end

    test "returns error for malformed CSV", %{test_dir: test_dir} do
      csv_path = Path.join(test_dir, "malformed.csv")
      File.write!(csv_path, "not,valid\ncsv\"with\"bad,quotes")

      result = NewModelArmy.ModelRouter.load_categories(csv_path)

      assert {:error, _reason} = result
    end
  end

  describe "ModelRouter.route/1" do
    setup do
      NewModelArmy.ModelRouter.load_categories(@default_csv_path)
      :ok
    end

    test "returns expected tuple shape" do
      {:ok, category, scores} = NewModelArmy.ModelRouter.route("What is 2+2?")

      assert is_atom(category)
      assert is_map(scores)
      assert Map.has_key?(scores, :quick)
      assert Map.has_key?(scores, :complex)
    end

    test "scores are floats between -1 and 1" do
      {:ok, _category, scores} = NewModelArmy.ModelRouter.route("Hello world")

      for {_cat, score} <- scores do
        assert is_float(score)
        assert score >= -1.0 and score <= 1.0
      end
    end

    test "routes simple factual question to quick" do
      {:ok, category, scores} = NewModelArmy.ModelRouter.route("What is the capital of France?")

      assert category == :quick
      assert scores[:quick] > scores[:complex]
    end

    test "routes complex analytical prompt to complex" do
      prompt =
        "Analyse the socioeconomic factors that contributed to the fall of the Roman Empire and compare them to modern societal challenges"

      {:ok, category, scores} = NewModelArmy.ModelRouter.route(prompt)

      assert category == :complex
      assert scores[:complex] > scores[:quick]
    end
  end

  describe "ModelRouter caching" do
    setup do
      NewModelArmy.ModelRouter.load_categories(@default_csv_path)
      :ok
    end

    test "returns identical result on repeat call" do
      prompt = "What colour is the sky?"

      result1 = NewModelArmy.ModelRouter.route(prompt)
      result2 = NewModelArmy.ModelRouter.route(prompt)

      assert result1 == result2
    end

    test "cache is populated after routing" do
      Cachex.clear(:nma_router_cache)

      prompt = "Test prompt for cache"
      {:ok, _cat, _scores} = NewModelArmy.ModelRouter.route(prompt)

      {:ok, count} = Cachex.size(:nma_router_cache)
      assert count == 1
    end

    test "load_categories clears cache" do
      prompt = "Another test prompt"
      {:ok, _cat, _scores} = NewModelArmy.ModelRouter.route(prompt)

      {:ok, count_before} = Cachex.size(:nma_router_cache)
      assert count_before >= 1

      NewModelArmy.ModelRouter.load_categories(@default_csv_path)

      {:ok, count_after} = Cachex.size(:nma_router_cache)
      assert count_after == 0
    end
  end
end


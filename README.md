# New Model Army

A toolkit for ML infrastructure in Elixir, focused on practical cost and performance optimisation for production deployments.

## Installation

```elixir
def deps do
  [
    {:new_model_army, "~> 0.1.0"}
  ]
end
```

### Requirements

- Elixir 1.14+
- EXLA backend (CPU works fine, GPU optional)

### GPU Acceleration (Optional)

The default CPU backend is fast enough for most routing workloads. For high-throughput scenarios, GPU acceleration requires CUDA toolkit and NCCL:

```bash
export XLA_TARGET=cuda12
mix deps.compile exla --force
```

---

## ModelRouter

Intelligent routing for production ML serving.

Routes prompts to appropriate model tiers based on semantic complexity, with the goal of reducing model spend and compute costs. Rather than sending every request to your largest model, route simple queries to smaller, cheaper models while preserving quality for complex tasks.

> **Note**: Cost savings depend heavily on your workload distribution and category definitions. Measure before and after in your environment.

### Quick Start

Add to your supervision tree:

```elixir
children = [
  {NewModelArmy, []}
]
```

Route prompts:

```elixir
NewModelArmy.ModelRouter.route("What is 2+2?")
#=> {:ok, :quick, %{quick: 0.85, complex: 0.62}}

NewModelArmy.ModelRouter.route("Explain the implications of quantum entanglement on cryptographic systems")
#=> {:ok, :complex, %{complex: 0.78, quick: 0.45}}
```

### Custom Categories

Create a CSV with category examples:

```csv
category,example
quick,What time is it?
quick,Define photosynthesis
complex,Compare and contrast the economic policies of...
complex,Write a detailed analysis of...
```

Load at startup:

```elixir
children = [
  {NewModelArmy, categories: "priv/my_categories.csv"}
]
```

Or reload at runtime:

```elixir
NewModelArmy.ModelRouter.load_categories("priv/updated_categories.csv")
```

### How It Works

1. Each category is defined by example prompts
2. Examples are embedded using `sentence-transformers/all-MiniLM-L6-v2`
3. Category embeddings are averaged to create centroids
4. Incoming prompts are embedded and compared via cosine similarity
5. Results are cached for 1 hour

---

## Roadmap

Planned components:

- **Request batching** — Intelligent batching for throughput optimisation
- **Response caching** — Semantic similarity caching for repeated queries
- **Load shedding** — Graceful degradation under pressure
- **Model pooling** — Scalable model instance management

## Licence

BSD3

# New Model Army

Production infrastructure for ML workloads in Elixir.

## What is this?

Nx, Bumblebee, and Axon handle the compute — tensors, models, training. This library handles the infrastructure layer: routing, batching, caching, and resilience patterns for production ML systems.

**Current components:**

- **Router** — route prompts to appropriate model tiers based on semantic complexity

**Planned:**

- Request batching
- Semantic caching
- Load shedding
- Model pooling

## Installation

```elixir
def deps do
  [
    {:new_model_army, "~> 0.1.0"}
  ]
end
```

Requires Elixir 1.14+. CPU works fine; GPU optional (see [GPU Acceleration](#gpu-acceleration)).

---

## Router

Route prompts to cheaper models when possible, expensive models when necessary.

Rather than sending every request to your largest model, analyse prompt complexity and route accordingly. Simple factual queries go to fast/cheap models; complex analytical tasks go to capable/expensive ones.

### Quick start

Add to your supervision tree:

```elixir
children = [
  {NewModelArmy.Router, []}
]
```

Route a prompt:

```elixir
{:ok, :quick, scores} = NewModelArmy.Router.route("What is 2+2?")
{:ok, :complex, scores} = NewModelArmy.Router.route("Analyse the trade-offs between SQL and NoSQL")
```

Use the result to select your model:

```elixir
def ask(prompt) do
  {:ok, category, _scores} = NewModelArmy.Router.route(prompt)

  model = case category do
    :quick -> "gpt-4o-mini"
    :complex -> "gpt-4o"
  end

  MyLLMClient.complete(model, prompt)
end
```

### How it works

1. Categories are defined by example prompts (via CSV)
2. On startup, examples are embedded using `sentence-transformers/all-MiniLM-L6-v2`
3. Embeddings are averaged to create a centroid per category
4. Incoming prompts are embedded and compared via cosine similarity
5. Best matching category is returned with all scores
6. Results are cached for 1 hour

```
┌─────────────────────────────────────────────────────────────────┐
│                         Router                                  │
│                                                                 │
│   "What is 2+2?"                                                │
│         │                                                       │
│         ▼                                                       │
│   ┌───────────┐    ┌─────────────────────────────────────────┐  │
│   │  Embed    │    │  Category Centroids                     │  │
│   │  Prompt   │    │                                         │  │
│   └─────┬─────┘    │  :quick   ●────── [0.12, 0.84, ...]     │  │
│         │          │                                         │  │
│         ▼          │  :complex ●────── [0.67, 0.23, ...]     │  │
│   [0.15, 0.82, ...]│                                         │  │
│         │          └─────────────────────────────────────────┘  │
│         │                       │                               │
│         └───── cosine sim ──────┘                               │
│                     │                                           │
│                     ▼                                           │
│         {:ok, :quick, %{quick: 0.85, complex: 0.42}}            │
│                                                                 │
└─────────────────────────────────────────────────────────────────┘
```

### Custom categories

The default categories are `:quick` and `:complex`. Define your own via CSV:

```csv
category,example
simple,What time is it?
simple,Define photosynthesis
coding,Write a function that sorts a list
coding,Fix this bug in my code
research,Analyse the causes of climate change
research,Compare these three academic papers
```

More examples per category improves accuracy. Aim for 20+ examples covering the variety of prompts you expect.

Load at startup:

```elixir
{NewModelArmy.Router, categories: "priv/my_categories.csv"}
```

Or reload at runtime:

```elixir
NewModelArmy.Router.load_categories("priv/updated_categories.csv")
```

### Using scores

The router returns scores for all categories. Use these for custom logic:

```elixir
{:ok, _best, scores} = NewModelArmy.Router.route(prompt)

cond do
  scores[:complex] > 0.8 -> use_gpt4(prompt)
  scores[:quick] > 0.7 -> use_gpt4_mini(prompt)
  true -> use_default(prompt)  # low confidence
end
```

### Error handling

Embedding failures return `{:error, reason}`. These are not cached.

```elixir
case NewModelArmy.Router.route(prompt) do
  {:ok, category, _scores} -> route_to_model(category, prompt)
  {:error, _reason} -> use_fallback_model(prompt)
end
```

---

## GPU Acceleration

The default CPU backend handles typical routing workloads fine. For high-throughput scenarios:

```bash
# CUDA 12
export XLA_TARGET=cuda12
mix deps.compile exla --force
```

---

## Status

Early development. The API may change before 1.0.

Current limitations:

- Single embedding process (no pooling yet)
- English-optimised (MiniLM-L6-v2)
- No telemetry hooks

---

## Roadmap

Building toward a complete production ML infrastructure toolkit:

| Component | Status | Description |
|-----------|--------|-------------|
| Router | ✅ Available | Semantic routing by prompt complexity |
| Batcher | 🔜 Planned | Intelligent request batching for throughput |
| Cache | 🔜 Planned | Semantic similarity caching |
| Shedder | 🔜 Planned | Graceful degradation under load |
| Pool | 🔜 Planned | Model instance management |

---

## Licence

BSD-3-Clause

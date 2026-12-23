# robot_lab-durable — Reference Documentation

Cross-session durable memory for the [RobotLab](https://github.com/MadBomber/robot_lab) LLM agent framework, backed by the [htm gem](https://madbomber.github.io/htm) (PostgreSQL + pgvector).

> [!CAUTION]
> This gem is under active development. APIs may change without notice.

## What it provides

- **`Durable::Adapter`** — thin wrapper around an `HTM` instance; created for a robot by name. Exposes `record` and `recall` methods plus direct `htm` access.
- **`Durable::Entry`** — presenter over raw HTM node hashes returned by recall. Provides typed fields.
- **`Durable::Hook`** — RobotLab hook handler that wires the `Adapter` lifecycle into `around_run` and `on_learn` automatically.
- **`RecallKnowledge`** tool — lets a robot query its durable memory before answering.
- **`RecordKnowledge`** tool — lets a robot persist new knowledge during a session.

## Prerequisites

- PostgreSQL with the pgvector extension enabled.
- The `htm` gem, 0.3 or newer — see documentation at https://madbomber.github.io/htm. An HTM database created by an earlier version needs `htm db migrate`, from the `htm-cli` gem (0.3.0 adds migrations 00017 to 00019).
- The `robot_lab` gem.

## Installation

```ruby
gem "robot_lab"
gem "robot_lab-durable"
```

## Quick Example

```ruby
require "robot_lab"
require "robot_lab/durable"

robot = RobotLab.build(
  name:          "advisor",
  system_prompt: "You are a financial advisor.",
  local_tools:   [RobotLab::RecallKnowledge, RobotLab::RecordKnowledge]
)
robot.on(RobotLab::Durable::Hook)

# run() sends no tools by default — tools: :inherit sends the attached ones
result = robot.run("What do you know about my risk tolerance?", tools: :inherit)
puts result.last_text_content
```

No `domain:` argument is required. The robot's `name` is passed to HTM as `robot_name`, which identifies the robot that stored each memory. HTM's long-term memory is shared, though: `recall` searches every stored node, not only those recorded by this robot.

---

## Adapter API

`Durable::Adapter` is initialised by `Hook.around_run` for each run and stored as a thread-local. It wraps `HTM.new(robot_name: name)`.

| Method | Arguments | Returns | Notes |
|--------|-----------|---------|-------|
| `record` | `content:` (String, required), `reasoning:` (String, optional), `category:` (String/Symbol, default `'fact'`), `gate:` (Symbol, default `:all`), `supersedes:` (Integer or Array, optional), `reason:` (String, default `reasoning`), `confidence:` (Float, optional), `evidence:` (node id or ids, optional) | Integer (HTM node_id) | Calls `htm.remember(content, gate:, supersedes:, reason:, status:, confidence:, evidence:, metadata: { reasoning:, category: })`. HTM deduplicates by SHA-256 content hash: repeating the same content keeps one node but raises its `restated_count`, which makes it rank higher in recall. First write wins: a duplicate returns the existing node id and does not update its stored `reasoning` or `category`. |
| `recall` | `query:` (String, required), `limit:` (Integer, default 20), `strategy:` (Symbol, default `:hybrid`), and the filters below | `Array<Entry>` | Calls `htm.recall(query, limit:, strategy:, raw: true)`, looks up the recalled nodes' metadata via `metadata_for` (HTM's raw recall rows do not include it), then wraps each result in `Entry.from_node`. |
| `metadata_for` | `node_ids` (Array of Integer) | `Hash` of node id => metadata Hash | One query: `HTM::Models::Node.where(id: node_ids).select_map(%i[id metadata])`. Returns `{}` without querying when `node_ids` is empty. |
| `htm` | — | `HTM` instance | Direct access to the underlying HTM object for advanced operations. |

### Recall filters

| Filter | Keeps |
|--------|-------|
| `category:` | Memories recorded in this category |
| `status:` | Memories known this way: `:asserted`, `:extracted`, `:inferred`, `:hypothesis`, or several |
| `min_confidence:` | Memories at least this confident; unrated ones count as 1.0 |
| `entity:`, `entities:` | Memories that mention the entity, or any of several. Needs HTM's entity extraction, which is off by default; without it nothing matches |

`explain: true` fills `Entry#explanation` with which searches found the entry and why it ranked where it did.

How HTM regards a new memory follows from its category: `observation` (what `robot.learn` persists) and `pattern` are recorded as inferred, everything else as stated directly. The first write decides, so memories stored before this version stay marked as stated.

### Accessing the current adapter

```ruby
adapter = RobotLab::Durable::Hook.current_adapter
```

Returns the `Adapter` for the current thread, or `nil` when called outside an active `around_run`. Useful for direct access from custom tools or middleware. `RobotLab::Durable::Hook.current_robot` likewise returns the robot whose run is active (or `nil`).

### Direct HTM access

```ruby
adapter = RobotLab::Durable::Hook.current_adapter
raw_nodes = adapter.htm.recall("risk tolerance", strategy: :vector, raw: true)
```

Use `adapter.htm` when you need HTM operations not exposed through `Adapter`, such as bulk deletion or direct node inspection.

### Profiles

HTM can keep a [profile](https://madbomber.github.io/htm/guides/profiles/) of a person, project or other entity: a short list of lasting statements about it. Recall finds memories that match a query; a profile is shown to the model on every run, whatever was asked. Name the entity when you register the hook:

```ruby
robot.on(RobotLab::Durable::Hook, context: { profile: "Maria Okafor", profile_max_tokens: 500 })
```

`profile` is a name, alias or id. `profile_max_tokens` is optional and leaves out whole entries to fit. The profile is a separate system message after the robot's own instructions, present only while the model is called.

**HTM never starts a profile by itself.** The entity must exist and someone must write the first entry:

```ruby
adapter = RobotLab::Durable::Adapter.new(robot_name: "setup")
note = adapter.record(content: "Maria Okafor asked for measurements in metric units, always")
adapter.htm.add_entity(note, "Maria Okafor", type: :person)
adapter.profile_add("Maria Okafor", kind: :instruction, content: "Give measurements in metric units", sources: [note])
```

- `profile`, `profile_context`, `profile_add`, `profile_edit`, `profile_remove` and `profile_restore` are passed straight to HTM. A write that breaks one of its rules raises `HTM::ProfileError`, whose `reason` says which.
- If HTM does not know the entity, a warning is logged and the run goes on without a profile. If the profile has no entries, nothing is shown.
- To choose the profile for each run, for example by signed-in user, set it in an earlier hook: `ctx.ext(:durable).profile = "Bob"` in `before_run`.
- Profiles are shared by all robots, and HTM's write gate does not check their entries. Do not put secrets in them.

### Write gate

HTM can check content for noise (terminal output, stack traces, bare acknowledgements) and well-known secret formats before storing it. **The check is off unless you turn it on in HTM's configuration**, for example with `HTM_WRITE_GATE__MODE=strict`:

| `write_gate.mode` | Flagged content |
|-------------------|-----------------|
| `off` (default) | Stored; nothing is checked. |
| `warn` | Stored, logged and stamped in the entry's metadata. |
| `strict` | Not stored. |

In `strict` mode a rejection does not stop the robot's run:

- `RecordKnowledge` returns `Not recorded: <why>` to the model, naming the field that was refused, and the text is not added to the robot's session learnings.
- A line learned with `robot.learn` stays in the session learnings but is not persisted; the reasons are logged as a warning.

The reasons never quote a secret, only its label (such as `aws_access_key`). `content` is checked for noise and secrets, `reasoning` for secrets only. Your own code can narrow the check for one call with `adapter.record(content:, gate: :secrets)` or turn it off for both fields with `gate: :none`. See HTM's [write gate guide](https://madbomber.github.io/htm/guides/write-gate/).

---

## Entry Fields

`Durable::Entry` is constructed via `Entry.from_node(node)` from a raw HTM node hash. HTM nodes use string keys (not symbols), so `from_node` reads `node['id']`, not `node[:id]`. HTM's raw recall rows have no `'metadata'` key; `Adapter#recall` merges it in from a separate lookup before calling `from_node`. A node with no stored metadata yields `reasoning: nil` and `category: :fact`.

| Field | Type | Description | Source in HTM node |
|-------|------|-------------|--------------------|
| `node_id` | Integer | Unique identifier for the stored node | `node['id']` |
| `content` | String | The stored knowledge text | `node['content']` |
| `reasoning` | String / nil | Optional rationale recorded at write time (by the first write of that content) | `node['metadata']['reasoning']` |
| `category` | Symbol | Category of knowledge (e.g. `:fact`, `:observation`) | `(node['metadata']['category'] || 'fact').to_sym` |
| `created_at` | Time | Timestamp exactly as returned by HTM (a `Time` from the PostgreSQL `created_at` column) — `Entry` passes it through without parsing or converting it | `node['created_at']` |
| `restated_count` | Integer | How many times the content was recorded | `node['restated_count']` |
| `epistemic_status` | Symbol | How it is known: `:asserted`, `:extracted`, `:inferred` or `:hypothesis` | `node['epistemic_status']` |
| `confidence` | Float / nil | 0.0 to 1.0, or nil when unrated | `node['confidence']` |
| `explanation` | Hash / nil | HTM's account of the ranking, when recalled with `explain: true` | `node['explain']` |

---

## Hook Lifecycle

The `Durable::Hook` handler implements three lifecycle callbacks.

### around_run

1. Reads `ctx.robot.name` from the run context.
2. Instantiates `Durable::Adapter.new(robot_name: name)`, which in turn creates `HTM.new(robot_name: name)`.
3. Stores the adapter and the robot as thread-locals so tools can reach them via `Hook.current_adapter` and `Hook.current_robot`.
4. Yields to execute the actual robot run.
5. In `ensure`, clears the thread-local adapter and robot so state never leaks to subsequent runs on the same thread.

### around_llm_generation

Shows the model the [profile](#profiles) set in the hook's `context:`, if any, for the length of the model call. It runs around the call rather than the run because `robot_lab` renders templates and applies agent skills in between, which would drop the profile or make it permanent.

### on_learn

Fires after each call to `robot.learn(text)`, but only persists when all of these hold:

1. `ctx.stored` is true — `robot.learn` sets this only when the text was actually added to the robot's in-memory `@learnings` list. If `text` is a substring of an existing learning, `ctx.stored` stays `false` and `on_learn` returns early without recording. (In the reverse case — an existing learning is a substring of `text` — `robot.learn` drops the shorter learning and stores `text`, so `ctx.stored` is `true`; see `robot.learn`'s dedup rule in `robot_lab` core.)
2. A durable session is active (`Hook.current_adapter` is non-nil).
3. `RecordKnowledge` has not just written the same text (see `Hook.already_recorded`).

When all hold, calls:

```ruby
adapter.record(content: ctx.text, category: :observation)
```

This persists the learning immediately. HTM's content-hash deduplication ensures that re-seeding the same fact across sessions does not create duplicate entries. Because the first write of a given content fixes its metadata, text that first reaches HTM through `on_learn` stays categorised as `observation` even if `RecordKnowledge` later records the same text under another category.

### Enabling the hook

```ruby
robot.on(RobotLab::Durable::Hook)
```

No additional context keys are required. The adapter is created from the robot's name automatically.

---

## Tools

### RecallKnowledge

Allows the LLM to query the robot's durable memory store.

| Parameter | Type | Required | Description |
|-----------|------|----------|-------------|
| `query` | String | yes | Natural-language description of the decision you are about to make |

`limit` and `strategy` are not exposed as tool parameters — the tool always calls `adapter.recall` with its defaults (`limit: 20`, `strategy: :hybrid`). Use `Hook.current_adapter` directly (see [Adapter API](#adapter-api)) if you need to control those.

Returns formatted text entries (`"[label] content — reasoning"`, one per line, prefixed with `"Relevant past knowledge:"`) when matches are found; the `" — reasoning"` part is omitted for entries stored without reasoning. Returns `"No relevant past knowledge found for: <query>. When in doubt, skip."` when the recall is empty, or `"No durable session active on this robot."` when no `Hook.current_adapter` is active (e.g. the hook wasn't registered with `robot.on`).

Implementation calls:

```ruby
Hook.current_adapter.recall(query: query)
```

The label starts with the entry's number and category, then adds only what is informative: `inferred` when it was not stated directly, its confidence when rated, and how often it was stated when more than once. For example: `[#42 pattern, inferred, confidence 0.6, stated 3 times]`.

The entries are followed by a reminder to pass the number of an outdated one in `supersedes`, and, when any entry was not stated directly, by a note to say so when using it.

The filters of `Adapter#recall` are not offered to the model. In trials with local models, they were set on ordinary questions and hid the answer: `category: fact` leaves out a corrected fact, and a stated-only filter leaves out every pattern. Call `Hook.current_adapter.recall` from your own tool if you need them.

### RecordKnowledge

Allows the LLM to persist new knowledge during a session.

| Parameter | Type | Required | Description |
|-----------|------|----------|-------------|
| `content` | String | yes | The knowledge text to store |
| `reasoning` | String | yes | Rationale or context for why this is being stored |
| `category` | String | yes | One of: fact, preference, pattern, correction |
| `supersedes` | Array of String | no | Numbers of the recalled memories this one replaces |
| `confidence` | Number | no | How sure the robot is, 0.0 to 1.0 |

The first three are required: neither `parameter` (which defaults to `required: true`) nor the tool's `execute` signature declares a default for them. (The `'fact'` default described in the [Adapter API](#adapter-api) applies only when calling `Adapter#record` directly, not through this tool.)

To correct a memory, the robot passes its number from the recall output in `supersedes`, normally with `category: correction`. For example, `supersedes: ["42"]` replaces the entry shown as `[#42 fact]`. HTM stores the correction and retires the old memory in one transaction, so the old one is no longer recalled. It is not erased: it stays in HTM's [timeline](https://madbomber.github.io/htm/guides/timeline/), with the reasoning as the reason for the change.

- If a number is not an active memory, nothing is stored and the tool returns `Not recorded: supersedes: no active node <id>`.
- HTM's memory is shared, so a robot can retire a memory that another robot recorded.
- The old text stays in the session learnings of a robot that learned it earlier in the same session; `robot_lab` has no call to remove one.

Returns `"Recorded: <content>"` on success (followed by `(replaces #42)` when it superseded a memory), `"Not recorded: <why>"` when HTM refuses the write, or `"No durable session active on this robot."` when no `Hook.current_adapter` is active.

Implementation calls:

```ruby
adapter.record(content: content, reasoning: reasoning, category: category, supersedes: node_ids(supersedes), confidence: confidence)
Hook.already_recorded(content) { learner&.learn(content) }   # learner = robot || Hook.current_robot
```

`robot.learn` adds the content to the robot's in-memory learnings, which `robot_lab` prepends to the user message on each later `run()` of the same robot object. It is called on the tool's own robot, which robot_lab (0.6.3+) binds at the start of each run whether the tool was attached as a bare class or an instance; a tool executed outside `Robot#run` falls back to the robot of the active durable run (`Hook.current_robot`). The `learn` call runs inside `Hook.already_recorded(content)`, so the subsequent `on_learn` callback does not write the text again and one tool call counts as one statement in HTM.

---

## HTM Recall Strategies

| Strategy | Mechanism | Best for |
|----------|-----------|----------|
| `:hybrid` | Retrieves full-text and tag candidates, re-ranks them by vector similarity, and merges the rankings (Reciprocal Rank Fusion) | General use — the adapter's default. Can miss memories that are semantically related but share no keyword or tag with the query; use `:vector` for those |
| `:vector` | Embedding-based cosine similarity (pgvector) | Semantic / conceptual queries where exact keywords are unknown |
| `:fulltext` | PostgreSQL full-text search (tsvector / tsquery) | Keyword lookup, proper nouns, technical identifiers |

---

## Day Trader Demo

`examples/01_day_trader.rb` demonstrates cross-session durable memory in a quantitative trading context.

It spawns two subprocesses:

- **`[GEN ]`** — GBM (Geometric Brownian Motion) stock price generator.
- **`[PRED]`** — SMA+EMA ensemble predictor that forecasts each window's high/low price range.

Each prediction window receives a GOOD / MISS verdict printed to the terminal. The durable agent accumulates parameter tuning knowledge across sessions: window sizes, smoothing factors, and band multipliers that worked well in past runs are recalled and applied, improving prediction accuracy over time.

The demo needs a Redis server on `localhost:6379`, the `redis` gem (in this repo's development Gemfile group) and `ruby_llm-providers-lms` gem (installed with `robot_lab`), an LM Studio server (`LMS_API_BASE`, default `http://localhost:1234/v1`), and PostgreSQL configured for HTM. LM Studio serves three models: the tuner (`LMS_MODEL`, default `qwen4-35b-a3b-mlx`, loaded with a context window of 16k tokens or more), and the ones the demo points HTM at for tagging (`LMS_TAG_MODEL`, default `openai/gpt-oss-20b`) and embedding (`LMS_EMBED_MODEL`, default `text-embedding-nomic-embed-text-v1.5`, whose 768 dimensions must match HTM's configured embedding dimensions). HTM's own embedding and tag provider settings are not used by the demo.

```
ruby examples/01_day_trader.rb
```

---

## Migration Guide — v0.2.x to v0.3.0

v0.3.0 replaces the YAML file store, the `Durable::Store` class, the `Durable::Reflector`, the `Durable::Learning` mixin, and the `skip_persist` mechanism with a direct adapter over the `htm` gem. All domain/confidence concepts are gone.

### Gemfile

```ruby
# Before
gem "robot_lab-durable"

# After — htm is installed automatically as a dependency of robot_lab-durable;
# ensure PostgreSQL + pgvector are available
gem "robot_lab-durable"
```

### Registering the hook

```ruby
# Before (v0.2.x)
robot.on(RobotLab::Durable::Hook, context: { domain: "finance" })

# After (v0.3.0) — no domain argument; the adapter is created from the robot's name
robot.on(RobotLab::Durable::Hook)
```

### Building a robot

```ruby
# Before (v0.2.x)
robot = RobotLab.build(
  name:         "advisor",
  system_prompt: "...",
  learn:        true,
  learn_domain: "finance"
)

# After (v0.3.0) — learn: / learn_domain: removed; use tools + hook instead
robot = RobotLab.build(
  name:          "advisor",
  system_prompt: "...",
  local_tools:   [RobotLab::RecallKnowledge, RobotLab::RecordKnowledge]
)
robot.on(RobotLab::Durable::Hook)
```

### Storage location

Before v0.3.0, knowledge was stored as YAML files under `~/.robot_lab/durable/`. In v0.3.0, all knowledge is stored in PostgreSQL via HTM. Existing YAML data is not migrated automatically — if you need to preserve past learnings, insert them into HTM using `adapter.record` before removing the old files.

### Removed classes

The following classes no longer exist and should be removed from any code that references them:

- `Durable::Store`
- `Durable::Reflector`
- `Durable::Learning` (mixin)
- `Hook.skip_persist` block helper

---

## Links

- [RobotLab Core](https://github.com/MadBomber/robot_lab)
- [HTM gem docs](https://madbomber.github.io/htm)
- [RubyGems](https://rubygems.org/gems/robot_lab-durable)
- [GitHub](https://github.com/MadBomber/robot_lab-durable)

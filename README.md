# robot_lab-durable

Cross-session durable memory for the [RobotLab](https://github.com/MadBomber/robot_lab) LLM agent framework, backed by the [htm gem](https://madbomber.github.io/htm) (PostgreSQL + pgvector).

> [!CAUTION]
> This gem is under active development. APIs may change without notice.

## What it provides

- **`Durable::Adapter`** — thin wrapper around an `HTM` instance; created for a robot by name. Exposes `record` and `recall` methods.
- **`Durable::Entry`** — presenter over raw HTM node hashes returned by recall. Provides typed fields: `node_id`, `content`, `reasoning`, `category`, `created_at`.
- **`Durable::Hook`** — RobotLab hook handler that wires the `Adapter` lifecycle into `around_run` and `on_learn` automatically.
- **`RecallKnowledge`** tool — lets a robot query its durable memory before answering.
- **`RecordKnowledge`** tool — lets a robot persist new knowledge during a session.

## Prerequisites

- PostgreSQL with the pgvector extension enabled.
- The `htm` gem, 0.3 or newer — see documentation at https://madbomber.github.io/htm. An HTM database created by an earlier version needs `htm db migrate`, from the `htm-cli` gem (0.3.0 adds migrations 00017 to 00019).
- The `robot_lab` gem.

## Installation

Add to your Gemfile:

```ruby
gem "robot_lab"
gem "robot_lab-durable"
```

Then run:

```
bundle install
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

## How It Works

### Hook lifecycle

`RobotLab::Durable::Hook` is registered via `robot.on(...)` and plugs into three lifecycle events:

- **`around_run`** — creates a thread-local `Adapter` instance keyed to `ctx.robot.name`, makes it (and the running robot, via `Hook.current_robot`) available to tools for the duration of the run, and clears it in `ensure` so state never leaks across run boundaries.
- **`around_llm_generation`** — shows the model a [profile](#profiles) while it is called, when one is set.
- **`on_learn`** — fires after each new session learning is stored in memory. When a durable session is active, persists the text via `adapter.record(content:, category: :observation)`.

### Adapter

`Durable::Adapter` wraps an `HTM` instance and provides two methods:

| Method | Description |
|--------|-------------|
| `record(content:, reasoning: nil, category: 'fact', gate: :all, supersedes: nil, reason: reasoning, confidence: nil, evidence: nil)` | Stores a memory entry. HTM deduplicates by SHA-256 content hash, so repeating identical content keeps one entry but raises its `restated_count`, which makes it rank higher in recall. The first write wins: a duplicate does not update the stored `reasoning` or `category`. |
| `recall(query:, limit: 20, strategy: :hybrid, category: nil, status: nil, min_confidence: nil, entity: nil, entities: nil, explain: false)` | Searches stored memory and returns an array of `Entry` objects. HTM's recall rows carry no metadata, so `reasoning` and `category` are fetched with one extra lookup of the recalled node ids. |
| `htm` | Direct access to the underlying `HTM` instance for advanced use. |

### Entry

`Durable::Entry` is a presenter built via `Entry.from_node(node)` over the raw hashes returned by `HTM#recall`. It exposes:

| Field | Type | Description |
|-------|------|-------------|
| `node_id` | Integer | Unique HTM node identifier |
| `content` | String | The stored knowledge text |
| `reasoning` | String / nil | Optional rationale recorded at write time |
| `category` | Symbol | `:fact`, `:observation`, or any custom value |
| `created_at` | Time | When the entry was first stored — passed through unchanged from the HTM node |
| `restated_count` | Integer | How many times the content was recorded |
| `epistemic_status` | Symbol | How it is known: `:asserted`, `:extracted`, `:inferred` or `:hypothesis` |
| `confidence` | Float / nil | 0.0 to 1.0, or nil when unrated |
| `explanation` | Hash / nil | HTM's account of the ranking, when recalled with `explain: true` |

## Tools

### RecallKnowledge

Calls `Hook.current_adapter.recall(query:)` with the query text provided by the LLM and returns formatted entries (`[label] content — reasoning`; the reasoning part is omitted when none was stored). Uses the `:hybrid` strategy by default.

The label starts with the entry's number and category, then adds only what is informative: `inferred` when it was not stated directly, its confidence when rated, and how often it was stated when more than once. For example: `[#42 pattern, inferred, confidence 0.6, stated 3 times]`.

The entries are followed by a reminder to pass the number of an outdated one in `supersedes`, and, when any entry was not stated directly, by a note to say so when using it.

The filters of `Adapter#recall` are not offered to the model. In trials with local models, they were set on ordinary questions and hid the answer: `category: fact` leaves out a corrected fact, and a stated-only filter leaves out every pattern. Call `Hook.current_adapter.recall` from your own tool if you need them.

### RecordKnowledge

Calls `adapter.record(content:, reasoning:, category:)` to persist a new memory, then calls `robot.learn(content)` to update session context. The robot is the tool's own: robot_lab (0.6.3+) binds it at the start of each run, whether `RobotLab::RecordKnowledge` was attached as a bare class or an instance. A tool executed outside `Robot#run` falls back to the robot of the active durable run (`Hook.current_robot`). The `learn` call does not write the text to HTM again, so one tool call counts as one statement.

The optional `confidence` (0.0 to 1.0) says how sure the robot is. How HTM regards a new memory follows from its category: `observation` (what `robot.learn` persists) and `pattern` are recorded as inferred, everything else as stated directly. The first write decides, so memories stored before this version stay marked as stated.

#### Correcting a memory

To correct a memory, the robot passes its number from the recall output in `supersedes`, normally with `category: correction`. For example, `supersedes: ["42"]` replaces the entry shown as `[#42 fact]`. HTM stores the correction and retires the old memory in one transaction, so the old one is no longer recalled. It is not erased: it stays in HTM's [timeline](https://madbomber.github.io/htm/guides/timeline/), with the reasoning as the reason for the change.

- If a number is not an active memory, nothing is stored and the tool returns `Not recorded: supersedes: no active node <id>`.
- HTM's memory is shared, so a robot can retire a memory that another robot recorded.
- The old text stays in the session learnings of a robot that learned it earlier in the same session; `robot_lab` has no call to remove one.

## Profiles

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

## Write gate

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

## Day Trader Demo

`examples/01_day_trader.rb` demonstrates cross-session durable memory in action. It spawns a GBM stock price generator and an SMA+EMA ensemble predictor as subprocesses. Output is colour-coded `[GEN ]` / `[PRED]` per process, with a GOOD/MISS verdict printed for each prediction window. The durable agent tunes its prediction parameters across sessions, accumulating knowledge about what works.

The demo needs a Redis server on `localhost:6379`, the `redis` gem (in this repo's development Gemfile group) and `ruby_llm-providers-lms` gem (installed with `robot_lab`), an LM Studio server (`LMS_API_BASE`, default `http://localhost:1234/v1`), and PostgreSQL configured for HTM. LM Studio serves three models: the tuner (`LMS_MODEL`, default `qwen4-35b-a3b-mlx`, loaded with a context window of 16k tokens or more), and the ones the demo points HTM at for tagging (`LMS_TAG_MODEL`, default `openai/gpt-oss-20b`) and embedding (`LMS_EMBED_MODEL`, default `text-embedding-nomic-embed-text-v1.5`, whose 768 dimensions must match HTM's configured embedding dimensions). HTM's own embedding and tag provider settings are not used by the demo.

```
ruby examples/01_day_trader.rb
```

## Links

- [RobotLab Core](https://github.com/MadBomber/robot_lab)
- [HTM gem docs](https://madbomber.github.io/htm)
- [RubyGems](https://rubygems.org/gems/robot_lab-durable)
- [GitHub](https://github.com/MadBomber/robot_lab-durable)

## License

MIT License — Copyright (c) 2025 Dewayne VanHoozer

## Contributing

Bug reports and pull requests are welcome on GitHub at https://github.com/MadBomber/robot_lab-durable.

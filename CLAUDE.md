# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What This Gem Does

`robot_lab-durable` gives RobotLab robots cross-session persistent memory backed by the `htm` gem (Hierarchical Temporal Memory). Knowledge is recorded by robots during a session and recalled in future sessions using hybrid semantic search (vector + full-text).

## Commands

```bash
bundle exec rake test        # Run full test suite
ruby -Ilib:test test/<file>  # Run a single test file
```

## Architecture

All source lives under `lib/robot_lab/durable/` plus two tool files at `lib/robot_lab/`.

**`Adapter`** (`durable/adapter.rb`) — Wraps an `HTM` instance for one robot. Two operations:
- `recall(query:, limit:, strategy:, category:, status:, min_confidence:, entity:, entities:, explain:)` — calls `htm.recall` and maps nodes to `Entry` structs. Strategies: `:vector`, `:fulltext`, `:hybrid` (default). HTM's raw recall rows carry no metadata, so `metadata_for(node_ids)` fetches it in one `HTM::Models::Node` query (the model is injectable via `node_source:` for tests)
- `record(content:, reasoning:, category:, gate:, supersedes:, reason:, confidence:, evidence:)` — calls `htm.remember` with metadata hash. `gate:` is for trusted callers; do not expose it through `RecordKnowledge`

**`Entry`** (`durable/entry.rb`) — `Data.define(:node_id, :content, :reasoning, :category, :created_at, :restated_count, :epistemic_status, :confidence, :explanation)`; the last four have defaults. `label` is the `#42 fact, ...` part of a recall line. Immutable value object. `category` is always a Symbol. Built via `Entry.from_node(node)` from raw HTM node hashes.

**`Hook`** (`durable/hook.rb`) — Subclass of `RobotLab::Hook` with `namespace = :durable`. Manages a per-thread `Adapter` instance:
- `around_run` — creates an `Adapter` for the robot, stores it and the robot in `Thread.current` (`Hook.current_adapter` / `Hook.current_robot`), tears both down in `ensure`
- `around_llm_generation` — adds the HTM entity profile named in the hook's `context: { profile: }` as a second system message (`ProfilePrompt`), then removes it. Not in `around_run`: template re-rendering and agent skills replace the instructions after that starts
- `on_learn` — called by the `:learn` hook family when the robot learns something; persists to HTM if `ctx.stored` is true, unless `RecordKnowledge` has just written the same text

**`RecallKnowledge`** (`recall_knowledge.rb`) — `RobotLab::Tool` subclass. Takes a `query` param, calls `Hook.current_adapter.recall`, formats results for the LLM, followed by `notes_for(entries)`. Do not offer the model the adapter's filters: live models set them on ordinary questions and miss answers. Returns "No relevant past knowledge found" when empty — instructs the robot to skip rather than guess.

**`RecordKnowledge`** (`record_knowledge.rb`) — `RobotLab::Tool` subclass. Takes `content`, `reasoning`, `category` and optional `supersedes` params. `supersedes` takes the `#id`s printed by `RecallKnowledge`; HTM retires those memories. Any `HTM::ValidationError` comes back as `Not recorded: <message>`. Calls `adapter.record` then `learner&.learn(content)` to update in-session memory immediately; `learner` is the tool's own robot (robot_lab ≥ 0.6.3 binds it at the start of each run, even for a tool attached as a bare class) or, for a tool executed outside `Robot#run`, `Hook.current_robot`. The `learn` call is wrapped in `Hook.already_recorded(content)` so `on_learn` does not write the text a second time, which would raise HTM's `restated_count`.

## Enabling

```ruby
require 'robot_lab'
require 'robot_lab/durable'

robot = RobotLab.build(
  name:        "advisor",
  local_tools: [RobotLab::RecallKnowledge, RobotLab::RecordKnowledge]
)
robot.on(RobotLab::Durable::Hook)
# run() sends no tools by default; tools: :inherit sends the attached ones
result = robot.run("Remember my preference for concise answers.", tools: :inherit)
```

## Valid Categories

`fact`, `preference`, `pattern`, `correction`, `observation`

The LLM is free to choose — these are stored as metadata strings and returned as Symbols in `Entry#category`. First write wins: HTM does not update the metadata of content it already holds. `Adapter::CATEGORY_STATUS` marks `observation` and `pattern` as `:inferred` in HTM; the rest are `:asserted`.

## Key Constraints

- Do not pass HTM's `include_history` through `Adapter#recall`: retired memories come back as ordinary rows and an `Entry` cannot tell them from current ones.
- The `Adapter` is scoped to `Thread.current` — it is NOT available across Ractors or Fibers.
- `RecordKnowledge` calls `robot.learn` internally; this triggers the `:learn` hook which calls `on_learn`. `Hook.already_recorded` makes `on_learn` skip the text the tool has just written.
- With `write_gate.mode: strict`, HTM raises `HTM::RejectedError`. `on_learn` logs the reasons and carries on; `RecordKnowledge` returns `Not recorded: <message>` and does not call `learn`. Neither may log or return the rejected text. HTM's gate reads only the content, so `Adapter#screen_reasoning` checks the reasoning for secrets.
- `Hook` loads only when `RobotLab::Hook` is defined; `RecallKnowledge`/`RecordKnowledge` load only when `RobotLab::Tool` is defined. Always `require 'robot_lab'` before `require 'robot_lab/durable'`.
- The `htm` gem manages its own storage backend (PostgreSQL with vector extensions). Ensure the HTM database is configured and migrated (`htm db migrate`, from the `htm-cli` gem) before use.

## Testing

- Minitest with SimpleCov (branch coverage tracked, no minimum threshold enforced yet)
- Tests stub `HTM` — do not use a real database in unit tests. Fakes must return rows shaped like real HTM raw recall rows (no `'metadata'` key)
- Coverage baseline: ~98% line / ~84% branch

## [Unreleased]

### Added

- Entity profiles: `robot.on(RobotLab::Durable::Hook, context: { profile: "Maria Okafor" })` shows the model HTM's profile of that entity on every run. `Adapter` passes `profile`, `profile_context`, `profile_add`, `profile_edit`, `profile_remove` and `profile_restore` to HTM. (#12)
- Memories record how they are known. `observation` and `pattern` are stored as inferred, other categories as stated directly, and `RecordKnowledge` and `Adapter#record` take an optional `confidence`. `Adapter#record` also takes `evidence:`. (#11)
- `Adapter#recall` filters by `category:`, `status:`, `min_confidence:`, `entity:` and `entities:`, and takes `explain:`. These are for code; `RecallKnowledge` does not offer them to the model, because models set them on ordinary questions and that hides answers. (#11)
- `RecallKnowledge` ends its reply with a reminder to pass the number of an outdated memory in `supersedes`, and says when entries were inferred. Without the reminder, a small local model recorded the correction but left the old memory active.
- `Entry` has `restated_count`, `epistemic_status`, `confidence` and `explanation`, and `direct?`. (#11)
- A correction can retire the memory it corrects: `RecordKnowledge` takes an optional `supersedes` list, and `Adapter#record` takes `supersedes:` and `reason:`. An id that is not an active memory is reported to the model and nothing is stored. (#10)
- HTM's write gate in `strict` mode no longer breaks a run: `RecordKnowledge` returns `Not recorded: <why>` to the model and learns nothing, and `on_learn` logs the reasons and carries on. `Adapter#record` accepts HTM's `gate:` option. (#9)
- With the write gate on, `reasoning` is checked for secrets as well. HTM itself checks only the content.

### Fixed

- **`RecordKnowledge` wrote every fact twice**: once itself and once through `robot.learn` and `on_learn`. HTM 0.3 counts the repeat in `restated_count`, so each fact ranked higher than it should and was protected from archiving. `on_learn` now skips text the tool has just written (new `Hook.already_recorded`). Counts already stored are not corrected. (#8)
- **Recalled entries lost `reasoning` and `category`.** HTM's raw recall rows do not include the `metadata` column, so every `Entry` came back with `reasoning: nil` and `category: :fact`. `Adapter#recall` now fetches the recalled nodes' metadata with one extra query (`Adapter#metadata_for`, via `HTM::Models::Node`).
- **`RecordKnowledge` attached as a bare class half-succeeded** — it wrote to HTM and then raised on `nil.learn`. The tool now falls back to the robot of the active durable run (new `Hook.current_robot`) and skips the `learn` step when no robot is available.
- `RecallKnowledge` no longer prints a dangling ` — ` for entries stored without reasoning.
- `examples/day_trader_lib/predictor.rb`: the durable tools are attached in `local_tools:` and the run passes `tools: :inherit`, so the tuner's tools are actually offered to the model.

### Changed

- `RecallKnowledge` lines now start with the memory's number: `[#42 fact] ...` instead of `[fact] ...`. The label also says when a memory was inferred, its confidence, and how often it was stated, where that is informative.
- Requires `htm ~> 0.3` (was unconstrained). Existing HTM databases need `htm db migrate` (from the `htm-cli` gem); 0.3.0 adds migrations 00017 to 00019. Recall, metadata lookup and recording were checked against htm 0.3.0 on PostgreSQL.
- `Gemfile.local` points at htm's current location (`../../htm_project/htm`) and uses minitest 6, like `Gemfile`.
- Requires `robot_lab` 0.6.3 or newer, which binds every `RobotLab::Tool` in a robot's `local_tools` to that robot at the start of each run. `RecordKnowledge` attached as a bare class now learns on its own robot; `Hook.current_robot` remains the fallback for a tool executed outside `Robot#run`.
- `Adapter.new` accepts an optional `node_source:` (defaults to `HTM::Models::Node`).
- `redis` added to the development/test Gemfile group for the Day Trader example.
- Gemspec description and `sig/robot_lab/durable.rbs` brought up to date with the current API.
- Docs corrected against the code: `run()` needs `tools: :inherit`, HTM recall is not scoped per robot, `Entry` field types, first-write-wins metadata, and `:hybrid` strategy trade-offs.

## [0.6.1] - 2026-11-19

### Changed

- **Minimum Ruby raised to 4.0.9.** `required_ruby_version` is now `>= 4.0.9` (was `>= 3.2.0`), and a `.ruby-version` file pins development to 4.0.9.
- **Requires `robot_lab ~> 0.6`** (was `~> 0.3.0`). Verified against robot_lab 0.6.1 and ruby_llm 2.2.3; no code changes were needed.

## [0.2.8] - 2026-09-09

Released in lockstep with `robot_lab` core v0.2.8: this gem now resolves the released core gem from RubyGems instead of the local sibling checkout (local-path development remains available via `BUNDLE_GEMFILE=Gemfile.local`). Also in this release: reek added to the development bundle, and gem lifecycle tasks moved to asgard.

### Added
- `.loki` Asgard task file: `test`, `rubocop`, `rubocop_fix`, `flog`, `flay`, `quality`, `build`, `install`, `release`, and `console` tasks via the Asgard task runner
- `flay_check` Rake task: structural code duplication gate (mass threshold 50); integrated into the `quality` Rake task
- `flay` and `minitest-reporters` gems added to development dependencies
- `test_output.txt`, `flay_output.txt`, `flog_output.txt`, and `rubocop_output.txt` added to `.gitignore`

### Changed
- `test/test_helper.rb`: test output redirected to `test_output.txt` via `$stdout` reassignment; `TerminalSummaryReporter` prints a single PASS/FAIL summary line to the terminal
- `Rakefile`: `rubocop` and `rubocop_fix` tasks removed (now owned by Asgard); `flay_check` integrated into the `quality` gate

## [0.3.0] - 2026-05-24

### Changed (breaking)
- **Backend replaced**: YAML file store replaced entirely by the `htm` gem (PostgreSQL + pgvector).
  `robot_lab-durable` is now a thin adapter between `robot_lab` and `htm`.
- `Durable::Entry` is now a presenter built from HTM node hashes via `Entry.from_node(node)`.
  Removed fields: `domain`, `confidence`, `use_count`. Added: `node_id`.
- `Durable::Hook` no longer manages a domain or seeds past knowledge into session memory.
  `around_run` initialises a thread-local `Adapter` from `ctx.robot.name`; `on_learn` persists
  new learnings via `adapter.record`. `Hook.current_adapter` returns the active adapter.
- `RecallKnowledge` and `RecordKnowledge` now delegate to `Hook.current_adapter` instead of a
  YAML store. The `domain:` parameter is removed from both tools.
- `Gemfile` updated: depends on published `htm` gem and local `robot_lab` path.

### Added
- `Durable::Adapter` — wraps `HTM.new(robot_name:)`, exposes `recall(query:, ...)` and
  `record(content:, reasoning:, category:)`. HTM deduplicates by content hash, eliminating
  the need for double-write prevention.
- Full test suite for `Durable::Adapter` (`test/robot_lab/durable/adapter_test.rb`) using a
  `FakeHTM` stand-in — no PostgreSQL required.
- `examples/01_day_trader.rb` — demo launcher that spawns the generator and predictor as
  subprocesses and relays their output with colour-coded `[GEN ]`/`[PRED]` prefixes.
- `examples/day_trader_lib/generator.rb` — XYZZY fake stock price stream via Redis (GBM model).
- `examples/day_trader_lib/predictor.rb` — SMA+EMA ensemble tuned by a durable agent;
  prints `✓ GOOD / ✗ MISS` verdict after each prediction window.

### Removed
- `Durable::Store` (YAML-backed per-domain file store).
- `Durable::Reflector` (end-of-run confidence promoter).
- `domain` concept throughout — HTM uses `robot_name` for scoping.
- `skip_persist` mechanism — HTM SHA-256 content deduplication makes it unnecessary.

## [0.2.1] - 2026-05-19

### Added
- `Durable::Entry` — immutable `Data.define` value object with `content`, `confidence`, `category`, `domain`, `use_count`, `created_at`, and `updated_at` fields
- `Durable::Store` — YAML-backed, file-locked per-domain knowledge persistence in `~/.robot_lab/durable/`
- `Durable::Reflector` — promotes session-level learnings into the durable store at end-of-run with confidence scoring and deduplication
- `Durable::Learning` mixin — included into `RobotLab::Robot` when `learn: true` and `learn_domain:` constructor params are set
- `RecallKnowledge` tool — lets robots query the durable store before making decisions
- `RecordKnowledge` tool — lets robots write new knowledge entries during a session
- Design document for future `DocumentStore::FileSystem` backend integration (`docs/document_store_backend_design.md`)

### Changed
- Version synchronized with robot_lab core 0.2.1

## [0.1.0] - 2026-05-07

- Initial release

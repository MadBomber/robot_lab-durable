# frozen_string_literal: true

require 'test_helper'

module RobotLab
  module Durable
    # Lightweight adapter double — no PostgreSQL required.
    class FakeAdapter
      attr_reader :records, :recalls

      def initialize
        @records = []
        @recalls = []
      end

      def record(content:, reasoning: nil, category: 'fact')
        @records << { content: content, reasoning: reasoning, category: category.to_s }
        @records.size
      end

      def recall(query:, **)
        @recalls << query
        []
      end
    end

    class HookTest < Minitest::Test
      def setup
        Thread.current[:robot_lab_durable_adapter] = nil
        Thread.current[:robot_lab_durable_robot]   = nil
        @robot        = build_robot
        @fake_adapter = FakeAdapter.new
      end

      def teardown
        Thread.current[:robot_lab_durable_adapter] = nil
        Thread.current[:robot_lab_durable_robot]   = nil
      end

      # ── current_robot ────────────────────────────────────────────────────────

      def test_current_robot_is_nil_by_default
        assert_nil Hook.current_robot
      end

      def test_around_run_sets_robot_during_block
        robot_during_run = nil
        run_with_fake_adapter { robot_during_run = Hook.current_robot }
        assert_same @robot, robot_during_run
      end

      def test_around_run_clears_robot_after_block
        run_with_fake_adapter { nil }
        assert_nil Hook.current_robot
      end

      def test_around_run_clears_robot_when_block_raises
        assert_raises(RuntimeError) { run_with_fake_adapter { raise 'boom' } }
        assert_nil Hook.current_robot
      end

      # ── current_adapter ──────────────────────────────────────────────────────

      def test_current_adapter_is_nil_by_default
        assert_nil Hook.current_adapter
      end

      def test_current_adapter_returns_adapter_when_set
        Thread.current[:robot_lab_durable_adapter] = @fake_adapter
        assert_same @fake_adapter, Hook.current_adapter
      end

      # ── around_run ───────────────────────────────────────────────────────────

      def test_around_run_sets_adapter_during_block
        adapter_during_run = nil
        run_with_fake_adapter { adapter_during_run = Hook.current_adapter }
        refute_nil adapter_during_run
        assert_same @fake_adapter, adapter_during_run
      end

      def test_around_run_clears_adapter_after_block
        run_with_fake_adapter { nil }
        assert_nil Hook.current_adapter
      end

      def test_around_run_clears_adapter_when_block_raises
        assert_raises(RuntimeError) { run_with_fake_adapter { raise 'boom' } }
        assert_nil Hook.current_adapter
      end

      # ── on_learn ─────────────────────────────────────────────────────────────

      def test_on_learn_records_when_stored_and_adapter_active
        Thread.current[:robot_lab_durable_adapter] = @fake_adapter
        Hook.on_learn(learn_ctx(text: 'Always freeze string literals', stored: true))
        assert_equal 1, @fake_adapter.records.size
        assert_equal 'Always freeze string literals', @fake_adapter.records.first[:content]
        assert_equal 'observation', @fake_adapter.records.first[:category]
      end

      def test_on_learn_skips_when_stored_false
        Thread.current[:robot_lab_durable_adapter] = @fake_adapter
        Hook.on_learn(learn_ctx(text: 'duplicate', stored: false))
        assert_empty @fake_adapter.records
      end

      def test_on_learn_skips_when_no_adapter_active
        Hook.on_learn(learn_ctx(text: 'orphan', stored: true))
        # No adapter set — should be a no-op, not raise
      end

      def test_on_learn_logs_a_rejected_write_and_carries_on
        rejection = HTM::RejectedError.new('Content was flagged', reasons: ['is a trivial acknowledgement'])
        log       = StringIO.new
        RobotLab.config.stub(:logger, Logger.new(log)) do
          Thread.current[:robot_lab_durable_adapter] = rejecting_adapter(rejection)
          Hook.on_learn(learn_ctx(text: 'ok thanks', stored: true))
        end
        assert_includes log.string, 'is a trivial acknowledgement'
        refute_includes log.string, 'ok thanks'
      end

      def test_on_learn_does_not_hide_other_errors
        Thread.current[:robot_lab_durable_adapter] = rejecting_adapter(HTM::DatabaseError.new('down'))
        assert_raises(HTM::DatabaseError) { Hook.on_learn(learn_ctx(text: 'fact', stored: true)) }
      end

      # ── already_recorded ─────────────────────────────────────────────────────

      def test_on_learn_skips_only_the_text_already_recorded
        Thread.current[:robot_lab_durable_adapter] = @fake_adapter
        Hook.already_recorded(" known \n") do
          Hook.on_learn(learn_ctx(text: 'known', stored: true))
          Hook.on_learn(learn_ctx(text: 'new', stored: true))
        end
        assert_equal(['new'], @fake_adapter.records.map { |record| record[:content] })
      end

      def test_already_recorded_ends_with_the_block_even_when_it_raises
        Thread.current[:robot_lab_durable_adapter] = @fake_adapter
        assert_raises(RuntimeError) { Hook.already_recorded('known') { raise 'boom' } }
        Hook.on_learn(learn_ctx(text: 'known', stored: true))
        assert_equal 1, @fake_adapter.records.size
      end

      def test_already_recorded_restores_the_outer_text_when_nested
        Thread.current[:robot_lab_durable_adapter] = @fake_adapter
        Hook.already_recorded('outer') do
          Hook.already_recorded('inner') { nil }
          Hook.on_learn(learn_ctx(text: 'outer', stored: true))
        end
        assert_empty @fake_adapter.records
      end

      # ── integration: on_learn inside around_run ───────────────────────────────

      def test_learning_during_run_is_persisted
        run_with_fake_adapter do
          Hook.on_learn(learn_ctx(text: 'blanch before freezing', stored: true))
        end
        assert_equal 1, @fake_adapter.records.size
        assert_equal 'blanch before freezing', @fake_adapter.records.first[:content]
      end

      private

      def rejecting_adapter(error)
        FakeAdapter.new.tap { |adapter| adapter.define_singleton_method(:record) { |**| raise error } }
      end

      def build_robot(name: 'test_robot')
        Struct.new(:learnings, :name) do
          def initialize(name)
            super([], name)
          end

          def learn(text)
            learnings << text unless learnings.include?(text)
            self
          end
        end.new(name)
      end

      def learn_ctx(text:, stored:)
        ctx = RobotLab::LearnHookContext.new(
          robot:            @robot,
          text:             text,
          learnings_before: @robot.learnings.dup
        )
        ctx.stored = stored
        ctx
      end

      def run_with_fake_adapter(&)
        fake = @fake_adapter
        Adapter.stub(:new, fake) do
          ctx = RobotLab::RunHookContext.new(robot: @robot, request: 'test')
          Hook.around_run(ctx, &)
        end
      end
    end
  end
end

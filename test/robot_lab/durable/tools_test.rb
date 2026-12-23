# frozen_string_literal: true

require 'test_helper'

module RobotLab
  module Durable
    class ToolsTest < Minitest::Test
      # Adapter double — no PostgreSQL required.
      class RecordingAdapter
        attr_reader :records, :queries, :superseded, :confidence, :filters
        attr_accessor :entries

        def initialize
          @records = []
          @queries = []
          @entries = []
        end

        def record(content:, reasoning: nil, category: 'fact', supersedes: nil, confidence: nil)
          @superseded = supersedes
          @confidence = confidence
          @records << { content: content, reasoning: reasoning, category: category.to_s }
          @records.size
        end

        def recall(query:, **filters)
          @queries << query
          @filters = filters
          @entries
        end
      end

      Learner = Struct.new(:learnings) do
        def learn(text)
          learnings << text
          self
        end
      end

      def setup
        clear_session
        @adapter = RecordingAdapter.new
        @robot   = Learner.new([])
      end

      def teardown = clear_session

      # ── RecordKnowledge ──────────────────────────────────────────────────────

      def test_record_without_durable_session_writes_nothing
        result = RecordKnowledge.new(robot: @robot).execute(content: 'c', reasoning: 'r', category: 'fact')
        assert_equal 'No durable session active on this robot.', result
        assert_empty @adapter.records
        assert_empty @robot.learnings
      end

      def test_record_with_bound_robot_records_and_learns
        start_session(robot: nil)
        result = RecordKnowledge.new(robot: @robot).execute(content: 'Risk averse', reasoning: 'said so',
                                                            category: 'preference')
        assert_equal 'Recorded: Risk averse', result
        assert_equal [{ content: 'Risk averse', reasoning: 'said so', category: 'preference' }], @adapter.records
        assert_equal ['Risk averse'], @robot.learnings
      end

      # Regression: attached as a bare class the tool has no robot; it used to
      # write to HTM and then raise NoMethodError on nil.learn.
      def test_record_without_bound_robot_learns_on_session_robot
        start_session(robot: @robot)
        result = RecordKnowledge.new.execute(content: 'Risk averse', reasoning: 'said so', category: 'preference')
        assert_equal 'Recorded: Risk averse', result
        assert_equal 1, @adapter.records.size
        assert_equal ['Risk averse'], @robot.learnings
      end

      # Regression (#8): learn fires on_learn, which used to write the text a
      # second time. A real robot is used so the real :learn hooks run.
      def test_record_writes_once_when_the_robot_has_the_durable_hook
        robot = durable_robot
        start_session(robot: robot)
        ['Risk averse', " padded \n"].each do |content|
          RecordKnowledge.new(robot: robot).execute(content: content, reasoning: 'r', category: 'preference')
        end

        assert_equal(%w[preference preference], @adapter.records.map { |record| record[:category] })
        assert_equal ['Risk averse', 'padded'], robot.learnings
      end

      def test_learning_after_a_record_is_still_persisted
        robot = durable_robot
        start_session(robot: robot)
        RecordKnowledge.new(robot: robot).execute(content: 'Risk averse', reasoning: 'r', category: 'preference')
        robot.learn('Likes bonds')

        assert_equal(['Risk averse', 'Likes bonds'], @adapter.records.map { |record| record[:content] })
      end

      def test_record_without_any_robot_still_records_and_succeeds
        start_session(robot: nil)
        result = RecordKnowledge.new.execute(content: 'c', reasoning: 'r', category: 'fact')
        assert_equal 'Recorded: c', result
        assert_equal 1, @adapter.records.size
      end

      # Rejected text must not reach the session learnings either: they are
      # prepended to later prompts, and the text may hold a secret.
      def test_record_reports_a_rejection_and_learns_nothing
        start_session(robot: @robot)
        rejection = HTM::RejectedError.new('Reasoning was flagged: contains a secret (aws_access_key); not stored')
        @adapter.define_singleton_method(:record) { |**| raise rejection }
        result = RecordKnowledge.new.execute(content: 'c', reasoning: 'r', category: 'fact')

        assert_equal 'Not recorded: Reasoning was flagged: contains a secret (aws_access_key); not stored', result
        assert_empty @robot.learnings
      end

      def test_record_supersedes_the_named_memories
        start_session(robot: @robot)
        result = RecordKnowledge.new.execute(content: 'new', reasoning: 'r', category: 'correction', supersedes: ['#42', 57])
        assert_equal [42, 57], @adapter.superseded
        assert_equal 'Recorded: new (replaces #42, #57)', result
      end

      def test_record_reports_an_id_that_cannot_be_superseded_and_learns_nothing
        start_session(robot: @robot)
        @adapter.define_singleton_method(:record) { |**| raise HTM::ValidationError, 'supersedes: no active node 99' }
        result = RecordKnowledge.new.execute(content: 'new', reasoning: 'r', category: 'correction', supersedes: [99])
        assert_equal 'Not recorded: supersedes: no active node 99', result
        assert_empty @robot.learnings
      end

      def test_node_ids_accepts_what_models_send
        tool = RecordKnowledge.new
        [nil, '', []].each { |blank| assert_empty tool.node_ids(blank) }
        ['#42', '42', 42, ['#42']].each { |one| assert_equal [42], tool.node_ids(one) }
        assert_equal [42, 57], tool.node_ids('#42, #57')
      end

      # Anything else is passed on, so HTM refuses it: silently dropping a bad
      # id would record the correction and leave the wrong memory active.
      def test_node_ids_keeps_what_it_cannot_read
        assert_equal ['the old one'], RecordKnowledge.new.node_ids('the old one')
      end

      def test_record_passes_the_confidence
        start_session(robot: @robot)
        RecordKnowledge.new.execute(content: 'c', reasoning: 'r', category: 'pattern', confidence: 0.6)
        assert_in_delta 0.6, @adapter.confidence
      end

      def test_learner_prefers_the_tools_own_robot
        other = Learner.new([])
        start_session(robot: other)
        assert_same @robot, RecordKnowledge.new(robot: @robot).learner
        assert_same other,  RecordKnowledge.new.learner
      end

      def test_learner_is_nil_outside_a_session_without_robot
        assert_nil RecordKnowledge.new.learner
      end

      # ── RecallKnowledge ──────────────────────────────────────────────────────

      def test_recall_without_durable_session
        assert_equal 'No durable session active on this robot.', RecallKnowledge.new.execute(query: 'q')
      end

      def test_recall_with_no_matches
        start_session(robot: @robot)
        assert_equal 'No relevant past knowledge found for: q. When in doubt, skip.',
                     RecallKnowledge.new.execute(query: 'q')
        assert_equal ['q'], @adapter.queries
      end

      def test_recall_formats_entries_with_category_and_reasoning
        start_session(robot: @robot)
        @adapter.entries = [
          entry(content: 'Prefers index funds', reasoning: 'stated twice', category: :preference),
          entry(content: 'Asked about bonds',   reasoning: nil,            category: :observation)
        ]
        expected = "Relevant past knowledge:\n" \
                   "[#1 preference] Prefers index funds — stated twice\n" \
                   '[#1 observation] Asked about bonds'
        assert_equal expected, RecallKnowledge.new.execute(query: 'funds')
      end

      def test_recall_passes_the_filters_it_was_given
        start_session(robot: @robot)
        RecallKnowledge.new.execute(query: 'q')
        assert_empty @adapter.filters
        RecallKnowledge.new.execute(query: 'q', category: '', stated_only: false)
        assert_empty @adapter.filters
        RecallKnowledge.new.execute(query: 'q', category: 'preference', stated_only: true)
        assert_equal({ category: 'preference', status: %i[asserted extracted] }, @adapter.filters)
      end

      # "Skip" would be wrong advice: the filter may have hidden the answer.
      def test_an_empty_filtered_recall_suggests_dropping_the_filter
        start_session(robot: @robot)
        assert_equal 'No knowledge matching those filters found for: q. Try again without category or stated_only.',
                     RecallKnowledge.new.execute(query: 'q', category: 'preference')
      end

      def test_recall_reports_a_refused_query
        start_session(robot: @robot)
        @adapter.define_singleton_method(:recall) { |**| raise HTM::ValidationError, 'Query cannot be empty' }
        assert_equal 'Could not recall: Query cannot be empty', RecallKnowledge.new.execute(query: '')
      end

      def test_format_entry_omits_blank_reasoning
        tool = RecallKnowledge.new
        assert_equal '[#1 fact] c',     tool.format_entry(entry(content: 'c', reasoning: '', category: :fact))
        assert_equal '[#1 fact] c — r', tool.format_entry(entry(content: 'c', reasoning: 'r', category: :fact))
      end

      private

      def durable_robot
        RobotLab.build(name: 'learner', system_prompt: 'test').tap { |robot| robot.on(Hook) }
      end

      def entry(content:, reasoning:, category:)
        Entry.new(node_id: 1, content: content, reasoning: reasoning, category: category, created_at: Time.utc(2026, 1, 1))
      end

      def start_session(robot:)
        Thread.current[:robot_lab_durable_adapter] = @adapter
        Thread.current[:robot_lab_durable_robot]   = robot
      end

      def clear_session
        Thread.current[:robot_lab_durable_adapter] = nil
        Thread.current[:robot_lab_durable_robot]   = nil
      end
    end
  end
end

# frozen_string_literal: true

require 'test_helper'

module RobotLab
  module Durable
    class EntryTest < Minitest::Test
      def build_node(overrides = {})
        {
          'id'         => overrides.fetch(:id, 42),
          'content'    => overrides.fetch(:content, 'Always use keyword arguments'),
          'metadata'   => overrides.fetch(:metadata, { 'reasoning' => 'Clearer call sites', 'category' => 'preference' }),
          'created_at' => overrides.fetch(:created_at, Time.utc(2026, 5, 6, 12))
        }
      end

      def test_from_node_sets_node_id
        entry = Entry.from_node(build_node(id: 7))
        assert_equal 7, entry.node_id
      end

      def test_from_node_sets_content
        entry = Entry.from_node(build_node(content: 'Use frozen string literals'))
        assert_equal 'Use frozen string literals', entry.content
      end

      def test_from_node_sets_reasoning_from_metadata
        entry = Entry.from_node(build_node(metadata: { 'reasoning' => 'Performance', 'category' => 'fact' }))
        assert_equal 'Performance', entry.reasoning
      end

      def test_from_node_sets_category_as_symbol_from_metadata
        entry = Entry.from_node(build_node(metadata: { 'category' => 'pattern' }))
        assert_equal :pattern, entry.category
      end

      def test_from_node_defaults_category_to_fact_when_missing
        entry = Entry.from_node(build_node(metadata: {}))
        assert_equal :fact, entry.category
      end

      def test_from_node_tolerates_nil_metadata
        entry = Entry.from_node(build_node(metadata: nil))
        assert_equal :fact, entry.category
        assert_nil entry.reasoning
      end

      def test_from_node_sets_how_the_memory_is_known
        row   = { 'restated_count' => 3, 'epistemic_status' => 'inferred', 'confidence' => 0.6, 'explain' => { 'strategy' => 'hybrid' } }
        entry = Entry.from_node(build_node.merge(row))
        assert_equal [3, :inferred, 0.6, { 'strategy' => 'hybrid' }],
                     entry.to_h.values_at(:restated_count, :epistemic_status, :confidence, :explanation)
      end

      def test_label_mentions_only_what_is_informative
        entry = Entry.from_node(build_node)
        assert_equal '#42 preference', entry.label
        assert_equal '#42 preference, inferred, confidence 0.6, stated 3 times',
                     entry.with(epistemic_status: :inferred, confidence: 0.6, restated_count: 3).label
      end

      def test_direct_tells_stated_from_concluded
        entry = Entry.from_node(build_node)
        %i[asserted extracted].each { |status| assert_predicate entry.with(epistemic_status: status), :direct? }
        %i[inferred hypothesis].each { |status| refute_predicate entry.with(epistemic_status: status), :direct? }
      end

      def test_knowledge_fields_have_defaults
        [Entry.from_node(build_node), Entry.new(node_id: 1, content: 'c', reasoning: nil, category: :fact, created_at: nil)].each do |entry|
          assert_equal [1, :asserted], [entry.restated_count, entry.epistemic_status]
          assert_nil entry.confidence
          assert_nil entry.explanation
        end
      end

      def test_from_node_sets_created_at
        entry = Entry.from_node(build_node(created_at: Time.utc(2026, 1, 1)))
        assert_equal Time.utc(2026, 1, 1), entry.created_at
      end

      def test_entry_is_immutable
        entry = Entry.from_node(build_node)
        assert_raises(NoMethodError) { entry.content = 'changed' }
      end

      def test_version_is_defined
        refute_nil RobotLab::Durable::VERSION
      end
    end
  end
end

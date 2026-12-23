# frozen_string_literal: true

module RobotLab
  module Durable
    Entry = Data.define(:node_id, :content, :reasoning, :category, :created_at,
                        :restated_count, :epistemic_status, :confidence, :explanation) do
      def initialize(restated_count: 1, epistemic_status: :asserted, confidence: nil, explanation: nil, **)
        super
      end

      def self.from_node(node)
        meta = node['metadata'] || {}
        new(
          node_id:          node['id'],
          content:          node['content'],
          reasoning:        meta['reasoning'],
          category:         (meta['category'] || 'fact').to_sym,
          created_at:       node['created_at'],
          restated_count:   node['restated_count'] || 1,
          epistemic_status: (node['epistemic_status'] || 'asserted').to_sym,
          confidence:       node['confidence'],
          explanation:      node['explain']
        )
      end

      # @return [Boolean] whether the memory was stated or copied, not concluded
      def direct?
        %i[asserted extracted].include?(epistemic_status)
      end

      # "#42 fact", then only what tells a robot something: how the memory is
      # known when it was not stated directly, its confidence when rated, and
      # how often it was stated when more than once. The number is what
      # RecordKnowledge takes in supersedes.
      #
      # @return [String]
      def label
        [
          "##{node_id} #{category}",
          (epistemic_status unless epistemic_status == :asserted),
          ("confidence #{confidence}" if confidence),
          ("stated #{restated_count} times" if restated_count > 1)
        ].compact.join(', ')
      end
    end
  end
end

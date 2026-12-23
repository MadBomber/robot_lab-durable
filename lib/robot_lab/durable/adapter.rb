# frozen_string_literal: true

require 'forwardable'
require 'htm'

module RobotLab
  module Durable
    class Adapter
      extend Forwardable

      # What the reasoning is checked for under each gate: secrets, unless none
      REASONING_SCOPES = { none: :none }.freeze

      # How HTM should regard a memory of each category (default: asserted, that
      # is, stated directly). Applies to new memories only.
      CATEGORY_STATUS = { 'observation' => :inferred, 'pattern' => :inferred }.freeze

      attr_reader :htm

      # Entity profiles, passed straight to HTM. A write that breaks a rule
      # raises HTM::ProfileError, whose +reason+ says which.
      def_delegators :@htm, :profile, :profile_context, :profile_add, :profile_edit, :profile_remove, :profile_restore

      # @param robot_name [String] name HTM registers this robot under
      # @param node_source [#where, nil] model used to look up node metadata;
      #   defaults to HTM::Models::Node (resolved lazily, after HTM has connected)
      def initialize(robot_name:, node_source: nil)
        @htm         = HTM.new(robot_name: robot_name)
        @node_source = node_source
      end

      # Recall entries relevant to a query using HTM hybrid search.
      #
      # @param query [String] Natural-language search string
      # @param limit [Integer] Maximum number of results
      # @param strategy [Symbol] :vector, :fulltext, or :hybrid
      # @param category [String, Symbol, nil] only memories recorded in this category
      # @param status [Symbol, Array<Symbol>, nil] only memories known this way:
      #   :asserted, :extracted, :inferred or :hypothesis
      # @param min_confidence [Float, nil] unrated memories count as 1.0
      # @param entity [String, nil] only memories that mention this entity; needs
      #   entity extraction, which HTM leaves off by default
      # @param entities [Array<String>, nil] as entity, for any of several
      # @param explain [Boolean] fill Entry#explanation with HTM's account of the ranking
      # @return [Array<Entry>]
      # @raise [HTM::ValidationError] for an invalid filter value
      #
      # Not every HTM#recall option is offered: with include_history, for one,
      # retired memories would come back looking current.
      #
      # :reek:LongParameterList :reek:BooleanParameter -- optional filters passed through to HTM#recall.
      def recall(query:, limit: 20, strategy: :hybrid, category: nil, status: nil, min_confidence: nil,
                 entity: nil, entities: nil, explain: false)
        nodes    = @htm.recall(query, limit: limit, strategy: strategy, raw: true,
                                      metadata: { 'category' => category&.to_s }.compact, status: status,
                                      min_confidence: min_confidence, entity: entity, entities: entities, explain: explain)
        metadata = metadata_for(nodes.reject { |node| node['metadata'] }.map { |node| node['id'] })
        nodes.map { |node| Entry.from_node(with_metadata(node, metadata)) }
      end

      # Look up the metadata hashes of the given nodes in one query.
      #
      # HTM's raw recall rows carry id, content, created_at and ranking columns
      # but not the metadata column, so the reasoning and category written by
      # #record have to be fetched separately.
      #
      # @param node_ids [Array<Integer>]
      # @return [Hash{Integer => Hash}] node id => metadata (string keys)
      def metadata_for(node_ids)
        return {} if node_ids.empty?

        node_source.where(id: node_ids).select_map(%i[id metadata]).to_h { |id, meta| [id, meta.to_h] }
      end

      # @return [#where] the model queried by #metadata_for
      def node_source
        @node_source ||= HTM::Models::Node
      end

      # Return the node with its metadata filled in from the lookup, unless the
      # recall row already carries one.
      #
      # @param node [Hash] raw HTM recall row (string keys)
      # @param metadata [Hash{Integer => Hash}] result of #metadata_for
      # @return [Hash]
      def with_metadata(node, metadata)
        return node if node['metadata']

        node.merge('metadata' => metadata[node['id']])
      end

      # Store content in HTM long-term memory.
      #
      # @param content [String]
      # @param reasoning [String, nil] Why this is worth remembering
      # @param category [String, Symbol] fact, preference, pattern, correction, or observation
      #   (also sets how HTM regards the memory, see CATEGORY_STATUS)
      # @param confidence [Float, nil] how sure the author is, 0.0 to 1.0
      # @param evidence [Integer, Array<Integer>, nil] memories this one rests on
      # @param gate [Symbol] what HTM's write gate looks for in content: :all,
      #   :secrets or :none. Reasoning is checked for secrets unless :none.
      #   For trusted callers; not offered to the robot.
      # @param supersedes [Integer, Array<Integer>, nil] active memories this one
      #   replaces: HTM retires them in the same transaction
      # @param reason [String, nil] why they are wrong now (default: reasoning)
      # @return [Integer] HTM node_id
      # @raise [HTM::ValidationError] when a superseded id is not an active memory, an
      #   evidence id is unknown or the confidence is invalid; nothing is stored
      # @raise [HTM::RejectedError] when write_gate.mode is strict and the gate
      #   flags the content or the reasoning; nothing is stored
      #
      # :reek:LongParameterList -- optional keywords passed through to HTM#remember.
      def record(content:, reasoning: nil, category: 'fact', gate: :all, supersedes: nil, reason: reasoning,
                 confidence: nil, evidence: nil)
        @htm.remember(
          content,
          gate:       gate,
          supersedes: supersedes,
          reason:     reason,
          status:     CATEGORY_STATUS.fetch(category.to_s, :asserted),
          confidence: confidence,
          evidence:   evidence,
          metadata:   HTM::WriteGate.stamped(
            { 'reasoning' => reasoning, 'category' => category.to_s },
            screen_reasoning([reasoning, reason].compact.uniq.join("\n"), gate)
          )
        )
      end

      # Check the reasoning for secrets. HTM's own gate reads only the content,
      # but the reasoning is stored beside it and handed back on recall.
      #
      # @param reasoning [String, nil]
      # @param gate [Symbol] see #record
      # @return [HTM::WriteGate::Assessment, nil] set when warn mode let a secret through
      # @raise [HTM::RejectedError] in strict mode, when the reasoning holds a secret
      def screen_reasoning(reasoning, gate)
        HTM::WriteGate.screen(reasoning, scope: REASONING_SCOPES.fetch(gate, :secrets), subject: 'Reasoning')
      end
    end
  end
end

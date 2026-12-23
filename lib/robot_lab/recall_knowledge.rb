# frozen_string_literal: true

module RobotLab
  class RecallKnowledge < Tool
    # The status filter for each value of stated_only: true keeps what was
    # stated or copied, not concluded; anything else does not filter
    STATED_ONLY = { true => %i[asserted extracted] }.freeze

    description 'Recall relevant knowledge from past sessions before making a decision. ' \
                'Use this when uncertain whether to include or skip content, or when you want ' \
                'to check if you have seen a similar situation before. ' \
                'When in doubt and no relevant knowledge is found, skip the action.'

    parameter :query, type: 'string', description: 'Natural language description of the decision you are about to make'
    parameter :category, type: 'string', required: false,
                         description: 'Only this category: fact, preference, pattern, correction or observation. Usually left out'
    parameter :stated_only, type: 'boolean', required: false,
                            description: 'true to leave out what was inferred rather than stated directly. Usually left out'

    def execute(query:, category: nil, stated_only: nil)
      adapter = RobotLab::Durable::Hook.current_adapter
      return 'No durable session active on this robot.' unless adapter

      filters = filters_for(category, stated_only)
      entries = adapter.recall(query: query, **filters)
      return nothing_found_message(query, filters) if entries.empty?

      "Relevant past knowledge:\n#{format_entries(entries)}"
    rescue HTM::ValidationError => e
      "Could not recall: #{e.message}"
    end

    # @param category [String, nil] blank counts as not given
    # @param stated_only [Boolean, nil]
    # @return [Hash] the Adapter#recall filters asked for, and no others
    def filters_for(category, stated_only)
      { category: category.to_s[/\S+/], status: STATED_ONLY[stated_only] }.compact
    end

    # What the robot is told when nothing was recalled. After a filtered search
    # "skip" would be wrong advice: the filter may have hidden the answer.
    #
    # @param query [String]
    # @param filters [Hash] result of #filters_for
    # @return [String]
    def nothing_found_message(query, filters)
      return no_knowledge_message(query) if filters.empty?

      "No knowledge matching those filters found for: #{query}. Try again without category or stated_only."
    end

    # What the robot is told when nothing relevant was recalled.
    #
    # @param query [String]
    # @return [String]
    def no_knowledge_message(query)
      "No relevant past knowledge found for: #{query}. When in doubt, skip."
    end

    # @param entries [Array<RobotLab::Durable::Entry>]
    # @return [String] one formatted line per entry
    def format_entries(entries)
      entries.map { |entry| format_entry(entry) }.join("\n")
    end

    # One line per entry: "[label] content — reasoning" (see Durable::Entry#label). The
    # reasoning part is omitted when the entry has none (e.g. learnings
    # persisted by on_learn).
    #
    # @param entry [RobotLab::Durable::Entry]
    # @return [String]
    def format_entry(entry)
      reasoning = entry.reasoning.to_s
      line      = "[#{entry.label}] #{entry.content}"
      reasoning.empty? ? line : "#{line} — #{reasoning}"
    end
  end
end

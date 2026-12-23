# frozen_string_literal: true

module RobotLab
  class RecallKnowledge < Tool
    # Notes that end a recall. A model reads them with the entries in front of it,
    # which works better than saying it only in the tool descriptions.
    CORRECTION_HINT = 'If one of these is now wrong or outdated, record the new fact ' \
                      'with its number in supersedes, so that the old one is no longer recalled.'
    INFERRED_NOTE   = 'Entries marked inferred or hypothesis are conclusions or guesses: nobody stated them. ' \
                      'Say so when you use one.'

    description 'Recall relevant knowledge from past sessions before making a decision. ' \
                'Use this when uncertain whether to include or skip content, or when you want ' \
                'to check if you have seen a similar situation before. ' \
                'When in doubt and no relevant knowledge is found, skip the action.'

    parameter :query, type: 'string', description: 'Natural language description of the decision you are about to make'

    # The filters of Adapter#recall are not offered to the model. Models set them
    # on ordinary questions, and that hides answers: category fact leaves out a
    # corrected fact, and stated-only leaves out every pattern and observation.
    # The label of each entry says how it is known instead.
    def execute(query:)
      adapter = RobotLab::Durable::Hook.current_adapter
      return 'No durable session active on this robot.' unless adapter

      entries = adapter.recall(query: query)
      return no_knowledge_message(query) if entries.empty?

      "Relevant past knowledge:\n#{format_entries(entries)}\n\n#{notes_for(entries)}"
    rescue HTM::ValidationError => e
      "Could not recall: #{e.message}"
    end

    # @param entries [Array<RobotLab::Durable::Entry>]
    # @return [String] the notes that apply to these entries, one per line
    def notes_for(entries)
      [(INFERRED_NOTE unless entries.all?(&:direct?)), CORRECTION_HINT].compact.join("\n")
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

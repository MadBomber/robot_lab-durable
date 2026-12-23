# frozen_string_literal: true

module RobotLab
  class RecordKnowledge < Tool
    description 'Record a piece of knowledge learned during this session. ' \
                'Use after a decision or discussion reveals something worth remembering: ' \
                'a user preference, a reliable pattern, or a factual insight. ' \
                'Recorded knowledge persists across future sessions. ' \
                'When something has changed or was wrong, recall it first, then record the new fact with ' \
                'category correction and the old memory\'s number in supersedes. Without supersedes the ' \
                'old memory stays and will be recalled again.'

    parameter :content,   type: 'string', description: 'The knowledge to record, in plain language (one clear statement)'
    parameter :reasoning, type: 'string',
                      description: 'Why this is worth remembering — the observation or discussion that led to it'
    parameter :category,  type: 'string', description: 'One of: fact, preference, pattern (a regularity that may not hold), ' \
                                                       'correction (replaces something recalled)'
    parameter :supersedes, type: 'array', required: false,
                           description: 'Numbers of the recalled memories this one replaces, e.g. ["42"] for [#42 fact]. ' \
                                        'Only use numbers shown by recall, and only for memories that are now wrong'
    parameter :confidence, type: 'number', required: false,
                           description: 'How sure this is, from 0.0 to 1.0. Give it when it is a guess, an inference or ' \
                                        'something the user is unsure of. Leave it out when it was stated as certain'

    # :reek:TooManyStatements -- linear guard, record, learn, reply; the rescue turns a refusal into the reply.
    def execute(content:, reasoning:, category:, supersedes: nil, confidence: nil)
      adapter = RobotLab::Durable::Hook.current_adapter
      return 'No durable session active on this robot.' unless adapter

      replaced = node_ids(supersedes)
      adapter.record(content: content, reasoning: reasoning, category: category,
                     supersedes: replaced, confidence: confidence)

      # Add the fact to the robot's session learnings (prepended to later runs).
      # It is already in HTM, so the on_learn callback must not write it again.
      RobotLab::Durable::Hook.already_recorded(content) { learner&.learn(content) }

      "Recorded: #{content}#{replaced_note(replaced)}"
    rescue HTM::ValidationError => e # includes the write gate's RejectedError
      # The message names the field and what was found, but never quotes a secret.
      "Not recorded: #{e.message}"
    end

    # The memory numbers in what the model sent: a list or a single value, with
    # or without the leading "#". Anything unreadable is kept as it is, for HTM
    # to refuse, because dropping it would leave the wrong memory active.
    #
    # @param supersedes [Array, String, Integer, nil]
    # @return [Array<Integer, String>]
    def node_ids(supersedes)
      Array(supersedes).join(',').split(',').map(&:strip).reject(&:empty?).map { |text| node_id(text) }
    end

    # @param text [String] one memory number, such as "#42"
    # @return [Integer, String] the number, or the text itself when it is not one
    def node_id(text)
      text[/\A#?(\d+)\z/, 1]&.to_i || text
    end

    # @param ids [Array<Integer>] the memories replaced
    # @return [String] " (replaces #42, #57)", or "" when there are none
    def replaced_note(ids)
      ids.empty? ? '' : " (replaces #{ids.map { |id| "##{id}" }.join(', ')})"
    end

    # The robot whose session learnings are updated: the tool's own robot
    # (robot_lab binds it at the start of each run, whether the tool was
    # attached as a class or an instance), otherwise the robot of the active
    # durable run, for a tool executed outside Robot#run.
    #
    # @return [RobotLab::Robot, nil]
    def learner
      robot || RobotLab::Durable::Hook.current_robot
    end
  end
end

# frozen_string_literal: true

module RobotLab
  class RecordKnowledge < Tool
    description 'Record a piece of knowledge learned during this session. ' \
                'Use after a decision or discussion reveals something worth remembering: ' \
                'a user preference, a reliable pattern, or a factual insight. ' \
                'Recorded knowledge persists across future sessions.'

    parameter :content,   type: 'string', description: 'The knowledge to record, in plain language (one clear statement)'
    parameter :reasoning, type: 'string',
                      description: 'Why this is worth remembering — the observation or discussion that led to it'
    parameter :category,  type: 'string', description: 'One of: fact, preference, pattern, correction'

    def execute(content:, reasoning:, category:)
      adapter = RobotLab::Durable::Hook.current_adapter
      return 'No durable session active on this robot.' unless adapter

      adapter.record(content: content, reasoning: reasoning, category: category)

      # Add the fact to the robot's session learnings (prepended to later runs).
      # It is already in HTM, so the on_learn callback must not write it again.
      RobotLab::Durable::Hook.already_recorded(content) { learner&.learn(content) }

      "Recorded: #{content}"
    rescue HTM::RejectedError => e
      # The message names the field and what was found, but never quotes a secret.
      "Not recorded: #{e.message}"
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

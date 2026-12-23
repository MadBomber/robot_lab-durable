# frozen_string_literal: true

module RobotLab
  module Durable
    class Hook < RobotLab::Hook
      self.namespace = :durable

      class << self
        # Initialize an HTM-backed adapter for the robot and make it available
        # thread-locally for the duration of the run, then tear it down.
        def around_run(ctx, &block)
          robot      = ctx.robot
          robot_name = robot.name || 'default'
          set_adapter(Adapter.new(robot_name: robot_name))
          set_robot(robot)
          block.call
        ensure
          clear_adapter
          clear_robot
        end

        # Show the model an HTM entity profile, when one is set with
        # +robot.on(Hook, context: { profile: 'Maria Okafor' })+.
        #
        # Around the generation rather than the run: by now robot_lab has
        # rendered the template and applied agent skills, which would
        # otherwise drop the profile or make it permanent.
        def around_llm_generation(ctx, &)
          options = ctx.local
          ProfilePrompt.new(ctx.robot.chat, profile_text(options.profile, options.profile_max_tokens)).during(&)
        end

        # @param entity [String, Integer, nil] name, alias or id
        # @param max_tokens [Integer, nil] whole entries are left out to fit
        # @return [String] the profile, or "" when there is none to show. An
        #   entity HTM cannot find is logged, and the run goes on without it.
        def profile_text(entity, max_tokens)
          return '' unless entity && current_adapter

          current_adapter.profile_context(entity, max_tokens: max_tokens)
        rescue HTM::NotFoundError, HTM::EntityError => e
          RobotLab.config.logger.warn("Durable: no profile shown: #{e.message}")
          ''
        end

        # Persist new session learnings to HTM long-term memory.
        # Text RecordKnowledge has just written is skipped: HTM would keep one
        # node, but count the repeat in restated_count and rank it higher.
        # Text HTM's write gate rejects is logged by reason and not persisted;
        # the run carries on.
        def on_learn(ctx)
          return unless ctx.stored
          return if ctx.text == Thread.current[:robot_lab_durable_recorded]

          adapter = current_adapter
          return unless adapter

          adapter.record(content: ctx.text, category: :observation)
        rescue HTM::RejectedError => e
          RobotLab.config.logger.warn("Durable: learning not persisted: #{e.reasons.join('; ')}")
        end

        # Run the block with +text+ marked as already written to HTM, so that
        # learning it does not write it again. Learning any other text inside
        # the block is persisted as usual.
        #
        # @param text [String] compared the way Robot#learn stores it (stripped)
        # @return [Object] the block's value
        def already_recorded(text)
          thread   = Thread.current
          previous = thread[:robot_lab_durable_recorded]
          thread[:robot_lab_durable_recorded] = text.to_s.strip
          yield
        ensure
          thread[:robot_lab_durable_recorded] = previous
        end

        # Returns the active durable adapter for the current thread, or nil.
        def current_adapter
          Thread.current[:robot_lab_durable_adapter]
        end

        # Returns the robot whose durable run is active on the current thread, or nil.
        def current_robot
          Thread.current[:robot_lab_durable_robot]
        end

        private

        def set_robot(robot)
          Thread.current[:robot_lab_durable_robot] = robot
        end

        def clear_robot
          Thread.current[:robot_lab_durable_robot] = nil
        end

        def set_adapter(adapter)
          Thread.current[:robot_lab_durable_adapter] = adapter
        end

        def clear_adapter
          Thread.current[:robot_lab_durable_adapter] = nil
        end
      end
    end
  end
end

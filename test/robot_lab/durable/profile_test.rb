# frozen_string_literal: true

require 'test_helper'
require 'tmpdir'

module RobotLab
  module Durable
    class ProfileTest < Minitest::Test
      PROFILE = "Profile of Maria (person), recalled from memory:\n- IDENTITY: Maria is an engineer"

      # Adapter double: answers profile_context, or raises the error it was given.
      class ProfileAdapter
        attr_reader :asked

        def initialize(answer = PROFILE)
          @answer = answer
          @asked  = []
        end

        def profile_context(entity, max_tokens: nil)
          @asked << [entity, max_tokens]
          raise @answer if @answer.is_a?(Exception)

          @answer
        end
      end

      # Sets the profile per run, as an app serving several users would.
      class CurrentUser < RobotLab::Hook
        def self.before_run(ctx) = ctx.ext(:durable).profile = 'Bob'
      end

      def setup
        @adapter = ProfileAdapter.new
        @robot   = build_robot
      end

      # ── ProfilePrompt ────────────────────────────────────────────────────────

      def test_the_profile_follows_the_instructions_and_is_removed_afterwards
        during = nil
        result = ProfilePrompt.new(@robot.chat, PROFILE).during do
          during = system_messages
          :result
        end
        assert_equal :result, result
        assert_equal ['Be brief.', PROFILE], during
        assert_equal ['Be brief.'], system_messages
      end

      def test_the_profile_is_removed_when_the_block_raises
        assert_raises(RuntimeError) { ProfilePrompt.new(@robot.chat, PROFILE).during { raise 'boom' } }
        assert_equal ['Be brief.'], system_messages
      end

      def test_an_empty_profile_adds_nothing
        ProfilePrompt.new(@robot.chat, '').during { assert_equal ['Be brief.'], system_messages }
      end

      def test_a_chat_without_instructions_gets_the_profile_first
        @robot.chat.with_instructions(nil)
        @robot.chat.add_message(role: :user, content: 'earlier')
        ProfilePrompt.new(@robot.chat, PROFILE).during { assert_equal(%i[system user], @robot.chat.messages.map(&:role)) }
        assert_empty system_messages
      end

      def test_instructions_changed_during_the_block_are_kept
        ProfilePrompt.new(@robot.chat, PROFILE).during { @robot.chat.with_instructions('Be thorough.') }
        assert_equal ['Be thorough.'], system_messages
      end

      # ── Hook, through a real run ─────────────────────────────────────────────

      def test_a_run_sees_the_profile_and_leaves_no_trace
        @robot.on(Hook, context: { profile: 'Maria', profile_max_tokens: 200 })
        2.times { run_robot }
        assert_equal [['Be brief.', PROFILE]] * 2, @seen
        assert_equal ['Be brief.'], system_messages
        assert_equal [['Maria', 200]] * 2, @adapter.asked
      end

      # Run parameters make robot_lab render the template again after the run
      # has started, replacing every system message.
      def test_the_profile_survives_a_template_rendered_during_the_run
        with_template("Tone: <%= tone %>\n") do
          @robot = build_robot(template: :helper, context: { tone: 'calm' })
          @robot.on(Hook, context: { profile: 'Maria' })
          run_robot(tone: 'loud')
        end
        assert_equal 1, @seen.size
        assert_match(/Tone: loud.*Be brief\./m, @seen.first.first)
        assert_equal PROFILE, @seen.first.last
        refute_includes system_messages, PROFILE
      end

      def test_no_profile_is_read_unless_one_is_set
        @robot.on(Hook)
        run_robot
        assert_equal [['Be brief.']], @seen
        assert_empty @adapter.asked
      end

      def test_another_hook_can_choose_the_profile_for_each_run
        @robot.on(CurrentUser)
        @robot.on(Hook, context: { profile: 'Maria' })
        run_robot
        assert_equal [['Bob', nil]], @adapter.asked
      end

      def test_a_missing_entity_is_logged_and_the_run_goes_on
        @adapter = ProfileAdapter.new(HTM::NotFoundError.new('Entity not found: Maria'))
        @robot.on(Hook, context: { profile: 'Maria' })
        log = StringIO.new
        RobotLab.config.stub(:logger, Logger.new(log)) { run_robot }
        assert_equal [['Be brief.']], @seen
        assert_includes log.string, 'Entity not found: Maria'
      end

      def test_other_errors_are_not_hidden
        @adapter = ProfileAdapter.new(HTM::DatabaseError.new('down'))
        @robot.on(Hook, context: { profile: 'Maria' })
        assert_raises(HTM::DatabaseError) { run_robot }
      end

      # ── Adapter ──────────────────────────────────────────────────────────────

      def test_the_adapter_passes_profile_calls_to_htm
        htm     = Minitest::Mock.new
        adapter = Adapter.allocate.tap { |a| a.instance_variable_set(:@htm, htm) }
        htm.expect(:profile_add, { id: 12 }, ['Maria'], kind: :identity, content: 'c')
        htm.expect(:profile_remove, { id: 12 }, [12])

        assert_equal({ id: 12 }, adapter.profile_add('Maria', kind: :identity, content: 'c'))
        adapter.profile_remove(12)
        htm.verify
        %i[profile profile_context profile_edit profile_restore].each { |name| assert_respond_to adapter, name }
      end

      private

      # A real robot whose only fake part is the model call.
      def build_robot(**)
        seen  = @seen = []
        robot = RobotLab.build(name: 'probe', system_prompt: 'Be brief.', **)
        robot.define_singleton_method(:ask) do |*, **|
          seen << messages.select { |message| message.role == :system }.map(&:content)
          RubyLLM::Message.new(role: :assistant, content: 'ok')
        end
        robot
      end

      def run_robot(**) = Adapter.stub(:new, @adapter) { @robot.run('hello', **) }

      def with_template(body)
        Dir.mktmpdir do |dir|
          File.write(File.join(dir, 'helper.md'), "---\nparameters:\n  tone: null\n---\n#{body}")
          previous = PM.config.prompts_dir
          PM.config.prompts_dir = dir
          yield
        ensure
          PM.config.prompts_dir = previous
        end
      end

      def system_messages = @robot.chat.messages.select { |message| message.role == :system }.map(&:content)
    end
  end
end

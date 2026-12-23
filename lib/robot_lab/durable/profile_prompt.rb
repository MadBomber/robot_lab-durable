# frozen_string_literal: true

module RobotLab
  module Durable
    # Puts an HTM entity profile among a chat's system messages for the length
    # of a block.
    #
    # The profile is a message of its own, placed after the robot's own
    # instructions, so those are never rewritten and nothing has to be put
    # back: only the added message is removed. Being second also keeps code
    # that reads the first system message as the robot's instructions correct.
    class ProfilePrompt
      # @param chat [RubyLLM::Chat, #messages]
      # @param text [String] the profile; nothing is added when it is empty
      def initialize(chat, text)
        @chat = chat
        @text = text
      end

      # @return [Object] the block's value
      def during
        return yield if @text.empty?

        begin
          add
          yield
        ensure
          remove
        end
      end

      def add
        messages = @chat.messages
        position = messages.rindex { |message| message.role == :system }
        messages.insert(position ? position + 1 : 0, RubyLLM::Message.new(role: :system, content: @text))
      end

      # Matched by content, not identity: compaction may have rebuilt the messages.
      def remove
        @chat.messages.reject! { |message| message.role == :system && message.content == @text }
      end
    end
  end
end

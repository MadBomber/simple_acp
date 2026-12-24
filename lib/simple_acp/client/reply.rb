# frozen_string_literal: true

module SimpleAcp
  class Client
    # The answer to a prompt, filled in while it streams.
    class Reply
      attr_reader :updates, :tool_calls, :plan, :usage
      attr_accessor :stop_reason

      def initialize
        @updates    = []
        @text       = +""
        @thoughts   = +""
        @tool_calls = {}
      end

      # What the agent said.
      def text = @text.dup

      # What the agent thought aloud.
      def thoughts = @thoughts.dup

      def cancelled? = stop_reason == "cancelled"
      alias to_s text

      def add(update)
        @updates << update
        case update
        when V1::SessionUpdate::AgentMessageChunk then @text << Content.to_text([update.content])
        when V1::SessionUpdate::AgentThoughtChunk then @thoughts << Content.to_text([update.content])
        when V1::SessionUpdate::ToolCall, V1::SessionUpdate::ToolCallUpdate then merge_tool_call(update)
        when V1::SessionUpdate::Plan then @plan = update.entries
        when V1::SessionUpdate::UsageUpdate then @usage = update
        end
        self
      end

      private

      # Tool calls by id, each a hash of its latest fields.
      def merge_tool_call(update)
        fields = update.to_h.except(:session_update, :tool_call_id).compact
        @tool_calls[update.tool_call_id] = (@tool_calls[update.tool_call_id] || {}).merge(fields)
      end
    end
  end
end

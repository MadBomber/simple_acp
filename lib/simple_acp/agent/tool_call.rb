# frozen_string_literal: true

module SimpleAcp
  class Agent
    # A tool call shown to the user.
    class ToolCall
      attr_reader :id, :title, :kind

      def initialize(turn, id, title:, kind:, status: :pending, content: nil, locations: nil, **fields)
        @turn  = turn
        @id    = id
        @title = title
        @kind  = kind
        fields[:locations] = paths(locations) if locations
        fields[:content]   = wrap(content) if content
        turn.session.update(:tool_call, tool_call_id: id, title:, kind:, status:, **fields)
      end

      # Changes what is shown. Content replaces the earlier content.
      def update(content: nil, locations: nil, **fields)
        fields[:content]   = wrap(content) if content
        fields[:locations] = paths(locations) if locations
        @turn.session.update(:tool_call_update, tool_call_id: id, **fields)
      end

      def complete(content = nil, **) = update(status: :completed, content:, **)
      def fail(content = nil, **) = update(status: :failed, content:, **)

      # Shows a change to a file.
      def diff(path, old_text, new_text)
        update(content: [{ type: :diff, path:, old_text:, new_text: }])
      end

      # Asks the user for permission. See {Turn#ask_permission}.
      def ask_permission(**) = @turn.ask_permission(self, **)

      # @api private
      def perform
        update(status: :in_progress)
        result = yield
        complete(result.is_a?(String) ? result : nil)
        result
      rescue Exception => e # rubocop:disable Lint/RescueException -- reported, then raised again
        fail(e.message) unless @turn.session.client.connection.closed?
        raise
      end

      private

      def wrap(content)
        Array(content.is_a?(Hash) ? [content] : content).map do |item|
          case item
          when V1::ToolCallContent then item
          when Hash then %w[diff terminal session content].include?(item[:type].to_s) ? item : nested(item)
          else nested(item)
          end
        end
      end

      def nested(item) = { type: :content, content: Content.block(item) }

      def paths(locations) = Array(locations.is_a?(Hash) ? [locations] : locations).map { it.is_a?(String) ? { path: it } : it }
    end
  end
end

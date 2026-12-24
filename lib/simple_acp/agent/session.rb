# frozen_string_literal: true

module SimpleAcp
  class Agent
    # A conversation, as the agent sees it.
    class Session
      # Update kinds that need a client capability.
      GATED_UPDATES = {
        notice: %i[session notices], compaction_update: %i[session compaction],
        compaction_summary_chunk: %i[session compaction], plan_update: %i[plan], plan_removed: %i[plan],
        subagent_update: %i[subagents], session_message: %i[subagents], session_message_chunk: %i[subagents]
      }.freeze

      attr_reader :id, :cwd, :mcp_servers, :additional_directories, :data, :client, :turn

      # @param hold [Boolean] keeps updates back until {#release}
      def initialize(id, setup, client, hold: false)
        @held   = [] if hold
        @id     = id
        @cwd    = setup.cwd
        @client = client
        @data   = {} # yours to use
        @lock   = Mutex.new
        @mcp_servers            = setup.mcp_servers
        @additional_directories = setup.additional_directories
      end

      # Sends any update, e.g. update(:current_mode_update, current_mode_id: "code").
      def update(kind, **fields)
        kind = kind.to_sym
        client.require!(*GATED_UPDATES[kind]) if GATED_UPDATES.key?(kind)
        update  = V1::SessionUpdate.new(session_update: kind, **fields)
        message = V1::SessionNotification.new(session_id: id, update:)
        @lock.synchronize { @held ? @held << message : notify(message) }
        nil
      end

      # @api private
      def release
        @lock.synchronize do
          held, @held = @held, nil
          held&.each { notify(it) }
        end
      end

      def say(content) = chunk(:agent_message_chunk, content)
      def think(content) = chunk(:agent_thought_chunk, content)

      # Repeats what the user said, when a loaded session is replayed.
      def replay_user(content) = chunk(:user_message_chunk, content)

      # Offers slash commands: commands(plan: "Make a plan", test: "Run the tests").
      def commands(**commands)
        list = commands.map { |name, description| { name: name.to_s, description: } }
        update(:available_commands_update, available_commands: list)
      end

      def title=(title)
        update(:session_info_update, title:)
      end

      # @api private
      def begin_turn(request, scope)
        @lock.synchronize do
          raise InvalidRequest, "The session is already answering a prompt" if @turn

          @turn = Turn.new(self, request, scope)
        end
      end

      # @api private
      def end_turn = @lock.synchronize { @turn = nil }

      private

      def notify(message) = client.connection.notify("session/update", message.to_wire)

      def chunk(kind, content)
        Content.wrap(content).each { update(kind, content: it) }
        nil
      end
    end
  end
end

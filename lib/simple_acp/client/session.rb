# frozen_string_literal: true

module SimpleAcp
  class Client
    # A conversation with an agent.
    class Session
      attr_reader :id, :cwd, :roots, :modes, :config_options, :commands, :title, :scope

      def initialize(id, client)
        @id       = id
        @client   = client
        @roots    = []
        @commands = []
        @lock     = Mutex.new
      end

      # Sends a prompt and waits for the whole answer. The block receives each
      # update as it arrives; an exception in it cancels the prompt.
      #
      #   session.prompt("Hello") { |update| ... }.text
      #
      # @param content [String, V1::ContentBlock, Array] see {Content}
      # @param timeout [Numeric, nil] seconds before the prompt is cancelled
      # @return [Reply]
      def prompt(content, timeout: nil, &block)
        prompt = Content.wrap(content)
        scope  = CancelScope.new
        begin_prompt(scope)
        reply = Reply.new
        response = with_timeout(timeout) do
          listen(-> { @client.call("session/prompt", session_id: id, prompt:) { prompt_sent } }, reply:, &block)
        end
        reply.tap { it.stop_reason = response.stop_reason }
      ensure
        end_prompt(scope) if scope
      end

      # Asks the agent to stop. The prompt then returns with what it has.
      def cancel
        scope = @lock.synchronize do
          @stopping = true if @scope
          send_cancel if @sent
          @scope
        end
        scope&.cancel
      end

      # The model options and others the agent offers, e.g. set("model", "opus").
      def set(option_id, value)
        fields  = [true, false].include?(value) ? { type: :boolean, value: } : { value: value.to_s }
        answer  = @client.call("session/set_config_option", session_id: id, config_id: option_id.to_s, **fields)
        @config_options = answer.config_options
      end

      def mode=(mode_id)
        @client.call("session/set_mode", session_id: id, mode_id: mode_id.to_s)
        @mode = mode_id.to_s
      end

      # @return [String, nil] the current mode's id
      def mode = @mode || modes&.current_mode_id

      def title=(title)
        @client.require!(:session_capabilities, :title)
        @client.call("session/set_title", session_id: id, title:)
        @title = title
      end

      def close
        @client.require!(:session_capabilities, :close)
        @client.call("session/close", session_id: id)
        nil
      end

      # @api private
      def open(answer, cwd:, additional_directories: [], **)
        @cwd            = cwd
        @roots          = [cwd, *additional_directories]
        @modes          = answer.modes
        @config_options = answer.config_options || []
        self
      end

      # Runs a call while the block receives this session's updates.
      # @api private
      def listen(work, reply: nil, &block)
        failure   = nil
        @listener = lambda do |update|
          reply&.add(update)
          block&.call(update) unless failure
        rescue StandardError => e
          failure = e
          cancel
        end
        answer = work.call
        raise failure if failure

        answer
      ensure
        @listener = nil
      end

      # @api private
      def receive(update)
        remember(update)
        @listener&.call(update)
      end

      private

      def begin_prompt(scope)
        @lock.synchronize do
          raise Error, "The session is already answering a prompt" if @scope

          @scope    = scope
          @sent     = false
          @stopping = false
        end
      end

      # A cancel must not overtake its prompt, so an early one waits for this.
      def prompt_sent
        @lock.synchronize do
          @sent = true
          send_cancel if @stopping
        end
      end

      def end_prompt(scope)
        @lock.synchronize { @scope = @sent = nil if @scope.equal?(scope) }
      end

      def send_cancel = @client.connection.notify("session/cancel", { "sessionId" => id })

      def remember(update)
        case update
        when V1::SessionUpdate::AvailableCommandsUpdate then @commands = update.available_commands
        when V1::SessionUpdate::ConfigOptionUpdate then @config_options = update.config_options
        when V1::SessionUpdate::CurrentModeUpdate then @mode = update.current_mode_id
        when V1::SessionUpdate::SessionInfoUpdate then @title = update.title if update.given?(:title)
        end
      end

      def with_timeout(seconds)
        return yield unless seconds

        expired = false
        timer = Thread.new do
          sleep seconds
          expired = true
          cancel
        rescue ConnectionClosed
          nil
        end
        answer = yield
        raise TimeoutError, "No answer within #{seconds} seconds" if expired

        answer
      ensure
        timer&.kill
      end
    end
  end
end

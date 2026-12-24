# frozen_string_literal: true

module SimpleAcp
  class Agent
    # One prompt and everything the agent does to answer it.
    #
    # When the user cancels, the next call on the turn, or the one now waiting
    # for the client, raises Cancelled. An agent need not do anything about it.
    class Turn
      # A finished command.
      Result = Data.define(:output, :exit_code, :signal, :truncated) do
        def success? = exit_code&.zero? || false
      end

      # What the user chose when asked for permission.
      Permission = Data.define(:option) do
        def allowed? = option&.kind.to_s.start_with?("allow")
        def always? = option&.kind.to_s.end_with?("always")
      end

      PERMISSION_OPTIONS = [
        { option_id: "allow_once", name: "Allow", kind: :allow_once },
        { option_id: "allow_always", name: "Always allow", kind: :allow_always },
        { option_id: "reject_once", name: "Reject", kind: :reject_once }
      ].freeze

      attr_reader :session, :prompt, :request, :scope

      def initialize(session, request, scope)
        @session = session
        @request = request
        @prompt  = request.prompt
        @scope   = scope
        @calls   = 0
      end

      # The prompt's text blocks, joined.
      def text = Content.to_text(prompt)

      def cancelled? = scope.cancelled?

      # Runs the block when the user cancels, to stop work of your own.
      def on_cancel(&) = scope.on_cancel(&)

      # Streams part of the answer.
      def say(content) = live { session.say(content) }

      # Streams part of the reasoning.
      def think(content) = live { session.think(content) }

      # Sends any session update.
      def update(kind, **) = live { session.update(kind, **) }

      # Shows the plan: plan("Read the code" => :completed, "Fix it" => :in_progress).
      def plan(steps = {}, priority: :medium, **more)
        entries = steps.merge(more).map { |content, status| { content:, status: status || :pending, priority: } }
        update(:plan, entries:)
      end

      # Reports a tool call. With a block, the call is in progress while the
      # block runs; its string value becomes the content, and an exception
      # marks the call failed.
      #
      #   turn.tool_call("Read config", kind: :read) { |call| turn.read_file("/etc/hosts") }
      def tool_call(title, kind: :other, **fields)
        live do
          id   = "call_#{@calls += 1}_#{SecureRandom.hex(4)}"
          call = ToolCall.new(self, id, title:, kind:, **fields)
          block_given? ? call.perform { yield call } : call
        end
      end

      # Asks the user to approve a tool call.
      # @return [Permission]
      def ask_permission(call, options: PERMISSION_OPTIONS)
        tool_call = call.is_a?(ToolCall) ? { tool_call_id: call.id, title: call.title, kind: call.kind } : call
        options   = options.map { V1::PermissionOption.cast(it) }
        outcome   = request_client("session/request_permission", tool_call:, options:).outcome
        chosen    = outcome.option_id if outcome.is_a?(V1::RequestPermissionOutcome::Selected)
        Permission.new(options.find { it.option_id == chosen })
      end

      # Reads a text file through the client, unsaved changes included.
      def read_file(path, line: nil, limit: nil)
        session.client.require!(:fs, :read_text_file)
        request_client("fs/read_text_file", path: absolute(path), **{ line:, limit: }.compact).content
      end

      def write_file(path, content)
        session.client.require!(:fs, :write_text_file)
        request_client("fs/write_text_file", path: absolute(path), content:)
        nil
      end

      # Runs a command in the client's terminal and waits for it.
      # @param call [ToolCall, nil] shows the terminal in this tool call
      # @return [Result]
      def run(command, *args, env: {}, cwd: session.cwd, limit: 1_000_000, call: nil)
        session.client.require!(:terminal)
        env = env.map { |name, value| { name: name.to_s, value: value.to_s } }
        id  = create_terminal(command:, args:, env:, cwd:, output_byte_limit: limit)
        begin
          scope.check!
          call&.update(content: [{ type: :terminal, terminal_id: id }])
          exit   = request_client("terminal/wait_for_exit", terminal_id: id)
          output = request_client("terminal/output", terminal_id: id)
          Result.new(output.output, exit.exit_code, exit.signal, output.truncated)
        ensure
          release(id)
        end
      end

      # Asks the user to fill in a form.
      #
      #   turn.ask("Which branch?", branch: { type: :string }) # => { "branch" => "main" }
      #
      # @return [Hash, nil] the answers, or nil if the user declined
      def ask(message, required: nil, **properties)
        session.client.require!(:elicitation, :form)
        schema = { type: :object, properties:, required: (required || properties.keys).map(&:to_s) }
        answer = request_client("elicitation/create", mode: :form, message:, requested_schema: schema)
        answer.content || {} if answer.is_a?(V1::CreateElicitationResponse::Accept)
      end

      # @api private
      def stop_reason(result)
        return "cancelled" if cancelled?
        return result.stop_reason if result.is_a?(V1::PromptResponse)

        result.is_a?(Symbol) && V1::StopReason.values.include?(result.to_s) ? result.to_s : "end_turn"
      end

      private

      def live
        scope.check!
        yield
      end

      # An answer that arrives together with a cancel is not used.
      def request_client(method, **params)
        session.client.call_client(method, scope:, session_id: session.id, **params).tap { scope.check! }
      end

      # Not cancellable, so that the id is always known and can be released.
      def create_terminal(**params)
        scope.check!
        session.client.call_client("terminal/create", session_id: session.id, **params).terminal_id
      end

      # Releasing also kills the command, so it happens after a cancel too.
      def release(id)
        session.client.call_client("terminal/release", session_id: session.id, terminal_id: id)
      rescue Error
        nil
      end

      def absolute(path) = File.expand_path(path, session.cwd)
    end
  end
end

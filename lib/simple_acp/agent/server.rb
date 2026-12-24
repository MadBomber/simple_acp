# frozen_string_literal: true

module SimpleAcp
  class Agent
    # One client's connection to an agent: checks what arrives, keeps the
    # sessions and calls the agent's handlers.
    class Server
      # Method => the handler, and what it is called with:
      # :request, or :session for the open session as well.
      ROUTES = {
        "session/list"              => %i[list_sessions request],
        "session/delete"            => %i[delete_session request],
        "session/options"           => %i[session_options request],
        "authenticate"              => %i[authenticate request],
        "logout"                    => %i[logout request],
        "auth/status"               => %i[auth_status request],
        "session/close"             => %i[close_session session],
        "session/set_title"         => %i[set_title session],
        "session/set_mode"          => %i[set_mode session],
        "session/set_config_option" => %i[set_config_option session]
      }.freeze
      OPENERS = { "session/load" => :load_session, "session/resume" => :resume_session }.freeze

      # Content kinds that need a capability.
      GATED_CONTENT = { V1::ContentBlock::Image => :image, V1::ContentBlock::Audio => :audio,
                        V1::ContentBlock::Resource => :embedded_context }.freeze

      attr_reader :connection, :client_capabilities, :client_info

      def initialize(agent)
        @agent    = agent
        @sessions = {}
        @lock     = Mutex.new
      end

      def start(transport, on_error: nil)
        @connection = Connection.new(transport, self, on_error:)
        @connection.start
      end

      def initialized? = !@client_capabilities.nil?

      # Whether the client advertised a capability, e.g. supports?(:fs, :read_text_file).
      def supports?(*path)
        value = path.reduce(@client_capabilities) { |node, name| node && node[name] }
        value ? true : false
      end

      # Raises Unsupported unless the client advertised the capability.
      def require!(*path)
        supports?(*path) or raise Unsupported, "The client does not support #{path.join(".")}"
      end

      # Calls a client method with typed parameters and returns a typed result.
      def call_client(method, scope: nil, **params)
        route  = V1.routes.fetch(method)
        result = @connection.request(method, route.request.new(**params).to_wire, scope:)
        route.response.from_wire(result || {})
      end

      # @return [#call, nil] the work to do for a request
      def receive_request(call)
        return -> { initialize_connection(call.params) } if call.method == "initialize"
        raise InvalidRequest, "Send initialize first" unless initialized?

        route = V1.routes[call.method]
        return extension(call) unless route&.side == :agent && !route.notification?

        dispatch(route, route.request.from_wire(call.params), call)
      end

      def receive_notification(method, params)
        return @agent.extensions[method]&.call(params) unless method == "session/cancel"

        session(V1::CancelNotification.from_wire(params).session_id).turn&.scope&.cancel
      end

      private

      def dispatch(route, request, call)
        case route.method
        when "session/new"    then -> { new_session(route, request, call) }
        when "session/prompt" then prompt(request, call)
        when *OPENERS.keys    then -> { open_session(route, request) }
        else
          name, wants = ROUTES.fetch(route.method)
          handler     = handler!(name, route.method)
          -> { simple(route, handler, request, wants, call.scope) }
        end
      end

      def initialize_connection(params)
        request = V1::InitializeRequest.from_wire(params)
        response = V1::InitializeResponse.new(
          protocol_version: PROTOCOL_VERSION, agent_capabilities: @agent.capabilities,
          agent_info: @agent.info, auth_methods: @agent.auth_methods
        )
        @client_info         = request.client_info
        @client_capabilities = request.client_capabilities
        response.to_wire
      end

      def extension(call)
        handler = @agent.extensions[call.method] or raise MethodNotFound, "Method not found: #{call.method}"
        -> { Schema::Types.dump(handler.call(call.params)) }
      end

      def handler!(name, method)
        @agent.handler(name) or raise MethodNotFound, "Method not found: #{method}"
      end

      def simple(route, handler, request, wants, scope)
        scope.check!
        session = session(request.session_id) if wants == :session
        result  = invoke(handler, *[session, request].compact)
        forget(session.id) if route.method == "session/close"
        reply(route, result)
      end

      # --- sessions ----------------------------------------------------------

      # The client learns the session's id from the answer, so updates the
      # handler sends wait until after it.
      def new_session(route, request, call)
        check_setup(request)
        session = Session.new(SecureRandom.uuid, request, self, hold: true)
        call.after_result { session.release }
        result  = (handler = @agent.handler(:new_session)) && invoke(handler, session, request)
        remember(session)
        reply(route, { session_id: session.id, **fields(result) })
      end

      # The session exists while its handler runs, so the handler can replay it.
      def open_session(route, request)
        handler = handler!(OPENERS.fetch(route.method), route.method)
        check_setup(request)
        session = Session.new(request.session_id, request, self)
        result  = invoke(handler, session, request)
        remember(session)
        reply(route, result)
      end

      def check_setup(request)
        capabilities = @agent.capabilities.session_capabilities
        raise InvalidParams, "systemPrompt is not supported" if request.system_prompt && !capabilities.system_prompt
        raise InvalidParams, "configOptions is not supported" if request[:config_options]&.any? && !capabilities.options
        raise InvalidParams, "cwd must be an absolute path" unless File.absolute_path?(request.cwd)
      end

      def remember(session) = @lock.synchronize { @sessions[session.id] = session }
      def forget(id) = @lock.synchronize { @sessions.delete(id) }&.turn&.scope&.cancel

      def session(id)
        @lock.synchronize { @sessions[id] } or raise ResourceNotFound.new("Session not found", data: { "sessionId" => id })
      end

      # --- prompts -----------------------------------------------------------

      # The turn begins here, on the reader thread, so that a cancel arriving
      # right behind the prompt finds it.
      def prompt(request, call)
        handler = handler!(:prompt, call.method)
        check_content(request.prompt)
        turn = session(request.session_id).begin_turn(request, call.scope)
        -> { run_turn(turn, handler) }
      end

      def check_content(blocks)
        accepted = @agent.capabilities.prompt_capabilities
        blocks.each do |block|
          kind = GATED_CONTENT[block.class]
          raise InvalidParams, "This agent does not accept #{kind} content" if kind && !accepted[kind]
        end
      end

      def run_turn(turn, handler)
        turn.scope.check!
        result = invoke(handler, turn)
        V1::PromptResponse.new(stop_reason: turn.stop_reason(result)).to_wire
      rescue StandardError
        raise unless turn.cancelled?

        V1::PromptResponse.new(stop_reason: :cancelled).to_wire
      ensure
        turn.session.end_turn
      end

      # --- answers -----------------------------------------------------------

      # Passes as many arguments as the handler takes.
      def invoke(handler, *args)
        arity = handler.arity
        handler.call(*(arity.negative? ? args : args.first(arity)))
      end

      def fields(result)
        case result
        when Schema::Model then result.to_h
        when Hash then result
        else {}
        end
      end

      # A handler's answer must fit the protocol; if not, the fault is ours.
      def reply(route, result)
        route.response.cast(result.is_a?(route.response) ? result : fields(result)).to_wire
      rescue InvalidParams => e
        raise Error, "the #{route.method} handler returned a bad answer: #{e.message}"
      end
    end
  end
end

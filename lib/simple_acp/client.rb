# frozen_string_literal: true

require "securerandom"
require_relative "client/permission"
require_relative "client/reply"
require_relative "client/session"

module SimpleAcp
  # Drives an agent. Usually made by {SimpleAcp.connect}.
  class Client
    # Client method => [the option that serves it, the method called there]
    SERVICES = {
      "fs/read_text_file"      => %i[files read_text_file],
      "fs/write_text_file"     => %i[files write_text_file],
      "terminal/create"        => %i[terminals create_terminal],
      "terminal/output"        => %i[terminals terminal_output],
      "terminal/wait_for_exit" => %i[terminals wait_for_terminal_exit],
      "terminal/kill"          => %i[terminals kill_terminal],
      "terminal/release"       => %i[terminals release_terminal]
    }.freeze

    attr_reader :agent_info, :agent_capabilities, :auth_methods, :connection

    # @param transport [#read, #write, #close]
    # @param permission [Symbol, #call] answers permission requests: :allow,
    #   :reject, or a callable that receives the request and returns either of
    #   those, an option or an option id. The default rejects.
    # @param files [Boolean, :read_only, Object] serves the agent's file requests
    # @param terminals [Boolean, Object] runs the agent's commands
    # @param elicitation [#call, nil] receives a form request; returns the answers or nil
    # @param on_update [#call, nil] receives (update, session) for every update
    # @param on_notification [#call, nil] receives (method, params) for all other notifications
    # @param extensions [Hash] method name => callable, for the agent's own "_" requests
    # @param capabilities [Hash] more client capabilities to advertise
    def initialize(transport, permission: :reject, files: false, terminals: false, elicitation: nil,
                   on_update: nil, on_notification: nil, extensions: {}, capabilities: {},
                   name: "simple_acp", version: VERSION, on_error: nil)
      @transport       = transport
      @permission      = Permission.new(permission)
      @services        = { files: file_service(files), terminals: terminals == true ? Terminals.new : terminals || nil }
      @elicitation     = elicitation
      @on_update       = on_update
      @on_notification = on_notification
      @extensions      = extensions
      @info            = { name:, version: }
      @capabilities    = own_capabilities.merge(capabilities)
      @sessions        = {}
      @lock            = Mutex.new
      @connection      = Connection.new(transport, self, on_error:)
    end

    # Connects and agrees on the protocol version.
    def start(timeout: 60)
      @connection.start
      answer = call("initialize", timeout:, protocol_version: PROTOCOL_VERSION,
                                  client_capabilities: @capabilities, client_info: @info)
      unless answer.protocol_version == PROTOCOL_VERSION
        raise Unsupported, "The agent speaks protocol version #{answer.protocol_version}, not #{PROTOCOL_VERSION}"
      end

      @agent_info         = answer.agent_info
      @agent_capabilities = answer.agent_capabilities
      @auth_methods       = answer.auth_methods
      self
    end

    # Whether the agent advertised a capability, e.g. supports?(:session_capabilities, :list).
    def supports?(*path)
      value = path.reduce(@agent_capabilities) { |node, name| node && node[name] }
      value ? true : false
    end

    # --- sessions ------------------------------------------------------------

    # Starts a conversation in a directory.
    def new_session(cwd: Dir.pwd, mcp_servers: [], **)
      setup  = { cwd: File.expand_path(cwd), mcp_servers: }
      answer = call("session/new", **setup, **)
      session(answer.session_id).open(answer, **setup, **)
    end

    # Reopens a saved conversation. The block receives its replayed updates.
    def load_session(id, cwd: Dir.pwd, mcp_servers: [], **, &)
      require!(:load_session)
      reopen("session/load", id, { cwd: File.expand_path(cwd), mcp_servers:, ** }, &)
    end

    # Reopens a saved conversation without replaying it.
    def resume_session(id, cwd: Dir.pwd, mcp_servers: [], **)
      require!(:session_capabilities, :resume)
      reopen("session/resume", id, { cwd: File.expand_path(cwd), mcp_servers:, ** })
    end

    # Every saved session, page after page.
    # @return [Enumerator::Lazy<V1::SessionInfo>]
    def sessions(cwd: nil)
      require!(:session_capabilities, :list)
      Enumerator.new do |list|
        cursor = nil
        loop do
          page = call("session/list", **{ cwd:, cursor: }.compact)
          page.sessions.each { list << it }
          cursor = page.next_cursor or break
        end
      end.lazy
    end

    def delete_session(id)
      require!(:session_capabilities, :delete)
      call("session/delete", session_id: id)
      nil
    end

    # --- signing in ----------------------------------------------------------

    def authenticate(method_id, timeout: nil)
      call("authenticate", timeout:, method_id: method_id.to_s)
      nil
    end

    def logout
      require!(:auth, :logout)
      call("logout")
      nil
    end

    def auth_status
      require!(:auth, :status)
      call("auth/status")
    end

    # --- everything else -----------------------------------------------------

    # Calls any agent method with typed parameters and returns a typed answer.
    def call(method, timeout: nil, scope: nil, **params, &)
      route  = V1.routes.fetch(method)
      result = @connection.request(method, route.request.new(**params).to_wire, timeout:, scope:, &)
      route.response.from_wire(result || {})
    rescue ConnectionClosed => e
      raise ConnectionClosed, (@transport.obituary if @transport.respond_to?(:obituary)) || e.message
    end

    # Calls one of the agent's own "_" methods with plain data.
    def call_extension(method, params = {}, timeout: nil) = @connection.request(method, params, timeout:)

    def close
      @connection.close
      @services[:terminals].close if @services[:terminals].respond_to?(:close)
    end

    def closed? = @connection.closed?

    # Raises Unsupported unless the agent advertised the capability.
    def require!(*path)
      supports?(*path) or raise Unsupported, "The agent does not support #{path.join(".")}"
    end

    # --- called by the connection --------------------------------------------

    # @api private
    def receive_request(call)
      return ask_permission(call) if call.method == "session/request_permission"
      return elicit(call) if call.method == "elicitation/create" && @elicitation

      extension = @extensions[call.method]
      return -> { Schema::Types.dump(extension.call(call.params)) } if extension

      serve(call)
    end

    # @api private
    def receive_notification(method, params)
      return @on_notification&.call(method, params) unless method == "session/update"

      message = V1::SessionNotification.from_wire(params)
      session = session(message.session_id)
      session.receive(message.update)
      @on_update&.call(message.update, session)
    end

    private

    def file_service(files)
      case files
      when true then Files.new
      when :read_only then Files.new(write: false)
      else files || nil
      end
    end

    def own_capabilities
      files = @services[:files]
      fs    = files.respond_to?(:capabilities) ? files.capabilities : service_capabilities(files)
      { fs:, terminal: !@services[:terminals].nil?, elicitation: (@elicitation && { form: {} }) }.compact
    end

    def service_capabilities(files)
      { read_text_file: files.respond_to?(:read_text_file), write_text_file: files.respond_to?(:write_text_file) }
    end

    # An update may arrive before the answer that names its session.
    def session(id) = @lock.synchronize { @sessions[id] ||= Session.new(id, self) }

    def reopen(method, id, setup, &)
      session = session(id)
      answer  = session.listen(-> { call(method, session_id: id, **setup) }, &)
      session.open(answer, **setup)
    end

    # When the prompt is cancelled the answer must be "cancelled", even while
    # the callable is still waiting for the user.
    def ask_permission(call)
      request   = V1::RequestPermissionRequest.from_wire(call.params)
      turn      = session(request.session_id).scope
      cancelled = V1::RequestPermissionResponse.new(outcome: { outcome: :cancelled }).to_wire
      key       = turn&.on_cancel { call.respond(cancelled) }
      lambda do
        @permission.answer(request).to_wire
      ensure
        turn&.off_cancel(key)
      end
    end

    def elicit(call)
      request = V1::CreateElicitationRequest.from_wire(call.params)
      lambda do
        answers = @elicitation.call(request)
        answer  = answers ? { action: :accept, content: answers.transform_keys(&:to_s) } : { action: :decline }
        V1::CreateElicitationResponse.new(**answer).to_wire
      end
    end

    def serve(call)
      name, action = SERVICES[call.method]
      service      = @services[name]
      raise MethodNotFound, "Method not found: #{call.method}" unless service.respond_to?(action || :call)

      route   = V1.routes.fetch(call.method)
      request = route.request.from_wire(call.params)
      session = session(request.session_id)
      -> { route.response.cast(service.public_send(action, request, session)).to_wire }
    end
  end
end

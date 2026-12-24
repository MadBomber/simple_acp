# frozen_string_literal: true

require "securerandom"
require_relative "agent/tool_call"
require_relative "agent/turn"
require_relative "agent/session"
require_relative "agent/server"

module SimpleAcp
  # An agent that ACP clients such as editors can run. Define handlers with
  # blocks:
  #
  #   agent = SimpleAcp.agent("echo", version: "1.0") do
  #     on_prompt { |turn| turn.say "You said: #{turn.text}" }
  #   end
  #   agent.run
  #
  # or by subclassing, where a method of the handler's name does the same:
  #
  #   class Echo < SimpleAcp::Agent
  #     def prompt(turn) = turn.say(turn.text)
  #   end
  #   Echo.new(name: "echo").run
  #
  # Defining a handler is all it takes to advertise what it supports.
  class Agent
    # Handler name => the capability it advertises.
    HANDLERS = {
      prompt:            nil,
      new_session:       nil,
      load_session:      { load_session: true },
      resume_session:    { session_capabilities: { resume: {} } },
      close_session:     { session_capabilities: { close: {} } },
      list_sessions:     { session_capabilities: { list: {} } },
      delete_session:    { session_capabilities: { delete: {} } },
      session_options:   { session_capabilities: { options: {} } },
      set_title:         { session_capabilities: { title: {} } },
      set_mode:          nil,
      set_config_option: nil,
      authenticate:      nil,
      logout:            { auth: { logout: {} } },
      auth_status:       { auth: { status: {} } }
    }.freeze

    attr_reader :name, :version, :title, :auth_methods, :extensions

    def initialize(name:, version: "0.0.0", title: nil)
      @name         = name
      @version      = version
      @title        = title
      @handlers     = {}
      @extensions   = {}
      @auth_methods = []
      @declared     = {}
    end

    HANDLERS.each_key do |handler|
      define_method(:"on_#{handler}") do |&block|
        @handlers[handler] = block
        self
      end
    end

    # Handles a method of your own. Its name must start with "_".
    def on_extension(method, &block)
      raise ArgumentError, "extension methods start with an underscore: #{method}" unless method.start_with?("_")

      @extensions[method] = block
      self
    end

    # Kinds of prompt content taken besides text and links:
    # :image, :audio, :embedded_context.
    def accepts(*kinds) = capabilities(prompt_capabilities: kinds.to_h { [it, true] })

    # Advertises capabilities the handlers do not imply; without arguments,
    # returns everything this agent supports.
    def capabilities(**extra)
      return (@declared = merge(@declared, extra)) && self if extra.any?

      implied = HANDLERS.filter_map { |handler, capability| capability if handler(handler) }
      V1::AgentCapabilities.new(**[*implied, @declared].reduce({}) { |all, one| merge(all, one) })
    end

    # Offers a way to sign in. Pair it with an `authenticate` handler.
    def auth_method(id, name, description: nil)
      @auth_methods << V1::AuthMethod.new(**{ id: id.to_s, name:, description: }.compact)
      self
    end

    # @return [Proc, Method, nil] what handles the named request
    def handler(name) = @handlers[name] || (method(name) if respond_to?(name))

    def info = V1::Implementation.new(**{ name:, version:, title: }.compact)

    # Serves one client on this process's stdin and stdout until it disconnects.
    # @param grace [Numeric] seconds running handlers get to finish
    def run(grace: 5)
      connection = serve(Transport.stdio)
      connection.wait
      connection.drain(grace)
    end

    # Serves one client over any transport, in the background.
    # @return [Connection]
    def serve(transport, on_error: nil) = Server.new(self).start(transport, on_error:)

    private

    def merge(left, right)
      left.merge(right) { |_, a, b| a.is_a?(Hash) && b.is_a?(Hash) ? merge(a, b) : b }
    end
  end
end

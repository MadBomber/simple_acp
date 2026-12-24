# frozen_string_literal: true

require_relative "simple_acp/version"
require_relative "simple_acp/errors"
require_relative "simple_acp/schema"
require_relative "simple_acp/content"
require_relative "simple_acp/transport"
require_relative "simple_acp/cancel_scope"
require_relative "simple_acp/connection"
require_relative "simple_acp/agent"
require_relative "simple_acp/agent_process"
require_relative "simple_acp/files"
require_relative "simple_acp/terminals"
require_relative "simple_acp/client"

# The Agent Client Protocol for Ruby: write agents that editors can run, and
# drive agents such as Claude Code from Ruby.
module SimpleAcp
  # The newest protocol version this library speaks.
  PROTOCOL_VERSION = 1

  # The release of the official v1 schema in schema/v1.json.
  SCHEMA_VERSION = "1.39.1"

  class << self
    # Defines an agent.
    #
    #   SimpleAcp.agent("echo") { on_prompt { |turn| turn.say turn.text } }.run
    def agent(name, version: "0.0.0", title: nil, &)
      Agent.new(name:, version:, title:).tap { it.instance_eval(&) if block_given? }
    end

    # Starts an agent program and connects to it. With a block, yields the
    # client, stops the program afterwards and returns the block's value.
    #
    #   SimpleAcp.connect("claude-agent-acp") do |client|
    #     puts client.new_session.prompt("Hello").text
    #   end
    def connect(*command, env: {}, chdir: nil, stderr: nil, timeout: 60, **options)
      process = AgentProcess.new(*command, env:, chdir:, stderr:)
      client  = Client.new(process, **options)
      begin
        client.start(timeout:)
      rescue StandardError
        client.close
        raise
      end
      return client unless block_given?

      begin
        yield client
      ensure
        client.close
      end
    end
  end
end

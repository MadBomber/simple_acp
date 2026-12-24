# frozen_string_literal: true

require "simple_acp"

module SimpleAcp
  # Runs an agent and a client in one process, for fast tests.
  #
  #   require "simple_acp/testing"
  #   SimpleAcp::Testing.connect(agent) do |client|
  #     assert_equal "hi", client.new_session.prompt("hi").text
  #   end
  module Testing
    def self.connect(agent, on_error: nil, **)
      near, far = Transport.pair
      server = agent.serve(far, on_error:)
      client = Client.new(near, on_error:, **).start(timeout: 5)
      return client unless block_given?

      yield client
    ensure
      if block_given?
        client&.close
        server&.close
      end
    end
  end
end

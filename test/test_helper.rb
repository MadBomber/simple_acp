# frozen_string_literal: true

require "minitest/autorun"
require "timeout"
require "tmpdir"
require "stringio"
require "simple_acp"
require "simple_acp/testing"
require "simple_acp/cli"

V1 = SimpleAcp::V1

class AcpTest < Minitest::Test
  # No test may hang: a deadlock is a failure.
  def run
    Timeout.timeout(20) { super }
  end

  def agent(name = "test", &) = SimpleAcp.agent(name, &)

  # Connects a client to an agent in this process, collecting handler errors.
  def connect(agent, **, &)
    @errors = []
    SimpleAcp::Testing.connect(agent, on_error: ->(error, _where) { @errors << error }, **, &)
  end

  def eventually(seconds = 3)
    limit = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
    until yield
      flunk "still not true after #{seconds} seconds" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > limit
      sleep 0.005
    end
  end
end

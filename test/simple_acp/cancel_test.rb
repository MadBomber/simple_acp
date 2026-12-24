# frozen_string_literal: true

require "test_helper"

class CancelTest < AcpTest
  # Prompts in the background, cancels once the block is true, returns the reply.
  def cancel_when(session, &)
    work = Thread.new { session.prompt("go") }
    eventually(&)
    session.cancel
    work.value
  end

  def test_cancel_while_streaming
    connect(agent { on_prompt { |turn| loop { turn.say("x"); sleep 0.002 } } }) do |client|
      session = client.new_session
      work = Thread.new { session.prompt("go") }
      sleep 0.05
      session.cancel
      assert_predicate work.value, :cancelled?
      refute_empty work.value.text
      assert_empty @errors
    end
  end

  def test_cancel_while_waiting_for_permission
    asked = Thread::Queue.new
    asking = agent { on_prompt { |turn| turn.tool_call("Delete") { |call| call.ask_permission } } }
    connect(asking, permission: ->(_) { asked << 1; sleep }) do |client|
      reply = cancel_when(client.new_session) { !asked.empty? }
      assert_predicate reply, :cancelled?
      assert_equal "failed", reply.tool_calls.values.first[:status]
    end
  end

  def test_cancel_while_a_command_runs_kills_it
    Dir.mktmpdir do |dir|
      pid_file = File.join(dir, "pid")
      runner = agent { on_prompt { |turn| turn.run("sh", "-c", "echo $$ > pid; sleep 60") } }
      connect(runner, terminals: true) do |client|
        reply = cancel_when(client.new_session(cwd: dir)) { File.size?(pid_file) }
        assert_predicate reply, :cancelled?
        eventually { !running?(File.read(pid_file).to_i) }
      end
    end
  end

  def test_an_agent_that_swallows_the_cancellation_still_ends_cancelled
    ready = Thread::Queue.new
    stubborn = agent do
      on_prompt { |turn| ready << 1; sleep 0.002 until turn.cancelled?; turn.say("x") rescue :refusal }
    end
    connect(stubborn) { |client| assert_predicate cancel_when(client.new_session) { !ready.empty? }, :cancelled? }
  end

  def test_on_cancel_stops_other_work
    ready = Thread::Queue.new
    waiting = agent do
      on_prompt do |turn|
        gate = Thread::Queue.new
        turn.on_cancel { gate.close }
        ready << 1
        gate.pop
      end
    end
    connect(waiting) { |client| assert_predicate cancel_when(client.new_session) { !ready.empty? }, :cancelled? }
  end

  def test_a_cancel_right_behind_the_prompt_is_not_lost
    near, far = SimpleAcp::Transport.pair
    agent { on_prompt { |turn| sleep 0.002 until turn.cancelled? } }.serve(far)
    near.write '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}'
    near.read
    near.write '{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/","mcpServers":[]}}'
    id = JSON.parse(near.read).dig("result", "sessionId")
    20.times do |n|
      near.write JSON.generate(jsonrpc: "2.0", id: n + 3, method: "session/prompt", params: { sessionId: id, prompt: [] })
      near.write JSON.generate(jsonrpc: "2.0", method: "session/cancel", params: { sessionId: id })
      assert_equal "cancelled", JSON.parse(near.read).dig("result", "stopReason")
    end
  ensure
    near.close
  end

  def test_the_session_works_after_a_cancel
    # Also cancels before the prompt is on its way.
    talker = agent { on_prompt { |turn| turn.text == "go" ? loop { turn.say("."); sleep 0.002 } : turn.say("back") } }
    connect(talker) do |client|
      session = client.new_session
      30.times do |n|
        assert_predicate cancel_when(session) { session.scope }, :cancelled?, "round #{n}"
        assert_equal "back", session.prompt("again").text
      end
    end
  end

  def test_prompt_timeout
    connect(agent { on_prompt { |turn| sleep 0.002 until turn.cancelled? } }) do |client|
      assert_raises(SimpleAcp::TimeoutError) { client.new_session.prompt("x", timeout: 0.05) }
    end
  end

  def test_one_prompt_at_a_time
    ready = Thread::Queue.new
    connect(agent { on_prompt { |turn| ready << 1; sleep 0.002 until turn.cancelled? } }) do |client|
      session = client.new_session
      cancel_when(session) do
        next false if ready.empty?

        assert_raises(SimpleAcp::Error) { session.prompt("second") }
        true
      end
    end
  end

  private

  def running?(pid)
    Process.kill(0, pid)
    true
  rescue Errno::ESRCH
    false
  end
end

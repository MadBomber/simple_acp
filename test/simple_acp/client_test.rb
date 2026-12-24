# frozen_string_literal: true

require "test_helper"

class ClientTest < AcpTest
  ECHO = [RbConfig.ruby, File.expand_path("../../examples/echo_agent.rb", __dir__)].freeze

  # What the agent learns when it asks for permission under a policy.
  def permission(policy)
    asking = agent { on_prompt { |turn| turn.say(turn.ask_permission(turn.tool_call("Edit")).option&.kind.to_s) } }
    connect(asking, permission: policy) { |client| client.new_session.prompt("x").text }
  end

  def test_permission_policies
    assert_equal "reject_once", permission(:reject)
    assert_equal "allow_once", permission(:allow)
    assert_equal "allow_always", permission(:allow_always)
    assert_equal "allow_once", permission(->(request) { request.options.first })
    assert_equal "allow_always", permission(->(_) { "allow_always" })
    assert_equal "reject_once", permission(->(_) {})
    assert_equal "", permission(->(_) { "no such option" })
    assert_raises(ArgumentError) { SimpleAcp::Client.new(nil, permission: :maybe) }
  end

  def test_an_error_in_the_block_cancels_and_is_raised
    connect(agent { on_prompt { |turn| loop { turn.say("x"); sleep 0.002 } } }) do |client|
      session = client.new_session
      assert_raises(KeyError) { session.prompt("x") { raise KeyError, "mine" } }
    end
  end

  def test_on_update_sees_everything
    seen = []
    connect(agent { on_prompt { |turn| turn.say("a") } }, on_update: ->(update, session) { seen << [update.session_update, session.id] }) do |client|
      session = client.new_session
      session.prompt("x")
      assert_equal [["agent_message_chunk", session.id]], seen
    end
  end

  def test_sessions_follow_pages
    pages = { nil => [%w[a b], "2"], "2" => [%w[c], nil] }
    paged = agent do
      on_list_sessions do |request|
        ids, next_cursor = pages[request.cursor]
        { sessions: ids.map { { session_id: it, cwd: "/" } }, next_cursor: }.compact
      end
    end
    connect(paged) { |client| assert_equal %w[a b c], client.sessions.map(&:session_id).to_a }
  end

  def test_missing_agent_capabilities_are_explained
    connect(agent) do |client|
      error = assert_raises(SimpleAcp::Unsupported) { client.load_session("x") }
      assert_match(/load_session/, error.message)
    end
  end

  def test_forms
    asking = agent { on_prompt { |turn| turn.say(turn.ask("Which?", branch: { type: :string }).inspect) } }
    connect(asking, elicitation: ->(request) { { branch: request.message } }) do |client|
      assert_equal({ "branch" => "Which?" }.inspect, client.new_session.prompt("x").text)
    end
    connect(asking, elicitation: ->(_) {}) { |client| assert_equal "nil", client.new_session.prompt("x").text }
  end

  def test_a_real_process
    SimpleAcp.connect(*ECHO) do |client|
      assert_equal "one two", client.new_session.prompt("one two").text
      @pid = client.instance_variable_get(:@transport).pid
    end
    assert_raises(Errno::ESRCH) { Process.kill(0, @pid) }
  end

  def test_missing_programs_and_dying_agents_are_explained
    assert_match(/Cannot start/, assert_raises(SimpleAcp::LaunchError) { SimpleAcp.connect("no-such-agent-here") }.message)
    error = assert_raises(SimpleAcp::ConnectionClosed) { SimpleAcp.connect("sh", "-c", "echo no key >&2; exit 3") }
    assert_match(/status 3: no key/, error.message)
  end

  def test_an_agent_that_ignores_us_is_killed
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_raises(SimpleAcp::TimeoutError) { SimpleAcp.connect("sh", "-c", "trap '' TERM; while :; do sleep 1; done", timeout: 0.1) }
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 6
  end

  def test_stray_output_cannot_corrupt_the_protocol
    script = <<~RUBY
      require "simple_acp"
      SimpleAcp.agent("noisy") do
        on_prompt { |turn| puts "stray"; $stdout.puts "more"; STDOUT.puts "even"; system("echo child"); turn.say("clean") }
      end.run
    RUBY
    noise = +""
    lib = File.expand_path("../../lib", __dir__)
    SimpleAcp.connect(RbConfig.ruby, "-I#{lib}", "-e", script, stderr: ->(line) { noise << line }) do |client|
      assert_equal "clean", client.new_session.prompt("x").text
    end
    %w[stray more even child].each { assert_includes noise, it }
  end
end

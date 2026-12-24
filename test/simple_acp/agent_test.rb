# frozen_string_literal: true

require "test_helper"

class AgentTest < AcpTest
  class Shouter < SimpleAcp::Agent
    def prompt(turn) = turn.say(turn.text.upcase)
    def list_sessions(_request) = { sessions: [{ session_id: "one", cwd: "/" }] }
  end

  def test_blocks_and_subclasses
    connect(agent { on_prompt { |turn| turn.say(turn.text) } }) do |client|
      reply = client.new_session.prompt("hello")
      assert_equal %w[hello end_turn], [reply.text, reply.stop_reason]
    end
    connect(Shouter.new(name: "loud")) { |client| assert_equal "HI", client.new_session.prompt("hi").text }
  end

  def test_capabilities_follow_from_handlers
    capabilities = Shouter.new(name: "x").capabilities
    assert capabilities.session_capabilities.list
    refute capabilities.session_capabilities.close
    refute capabilities.load_session
    both = agent { on_load_session { nil }; on_close_session { nil }; accepts :image }.capabilities
    assert both.load_session && both.session_capabilities.close && both.prompt_capabilities.image
  end

  def test_the_agent_introduces_itself
    connect(SimpleAcp.agent("me", version: "2.0", title: "Me!") { auth_method :key, "API key" }) do |client|
      assert_equal %w[me 2.0 Me!], client.agent_info.then { [it.name, it.version, it.title] }
      assert_equal "key", client.auth_methods.first.id
    end
  end

  def test_requests_before_initialize_are_refused
    near, far = SimpleAcp::Transport.pair
    agent.serve(far)
    near.write '{"jsonrpc":"2.0","id":1,"method":"session/new","params":{"cwd":"/"}}'
    assert_equal(-32_600, JSON.parse(near.read).dig("error", "code"))
  ensure
    near.close
  end

  def test_session_setup_reaches_the_handler
    seen = nil
    quiet = agent do
      on_new_session do |session|
        seen = session
        { modes: { current_mode_id: "ask", available_modes: [{ id: "ask", name: "Ask" }] } }
      end
    end
    connect(quiet) do |client|
      session = client.new_session(cwd: "/tmp", mcp_servers: [{ name: "db", command: "x" }])
      assert_equal "ask", session.mode
      assert_equal ["/tmp", "db", session.id], [seen.cwd, seen.mcp_servers.first.name, seen.id]
    end
  end

  def test_updates_from_the_new_session_handler_follow_the_answer
    greeter = agent { on_new_session { |session| session.commands(help: "Help"); nil } }
    near, far = SimpleAcp::Transport.pair
    greeter.serve(far)
    near.write '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}'
    near.write '{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/","mcpServers":[]}}' if near.read
    answer, update = Array.new(2) { JSON.parse(near.read) }
    assert_equal 2, answer["id"]
    assert_equal answer.dig("result", "sessionId"), update.dig("params", "sessionId")
  ensure
    near.close
  end

  def test_session_data_lasts_between_turns
    counter = agent { on_prompt { |turn| turn.say((turn.session.data[:n] = turn.session.data.fetch(:n, 0) + 1).to_s) } }
    connect(counter) do |client|
      session = client.new_session
      assert_equal %w[1 2], Array.new(2) { session.prompt("x").text }
      assert_equal "1", client.new_session.prompt("x").text
    end
  end

  def test_unknown_sessions_methods_and_content_are_refused
    connect(agent { on_prompt { nil } }) do |client|
      assert_raises(SimpleAcp::ResourceNotFound) { client.call("session/prompt", session_id: "no", prompt: []) }
      assert_raises(SimpleAcp::MethodNotFound) { client.call("session/list") }
      error = assert_raises(SimpleAcp::InvalidParams) do
        client.new_session.prompt({ type: :image, data: "", mime_type: "image/png" })
      end
      assert_match(/image/, error.message)
      assert_raises(SimpleAcp::InvalidParams) { client.call("session/new", cwd: "relative") }
    end
  end

  def test_stop_reasons
    connect(agent { on_prompt { |turn| turn.text.to_sym } }) do |client|
      session = client.new_session
      assert_equal "refusal", session.prompt("refusal").stop_reason
      assert_equal "end_turn", session.prompt("whatever").stop_reason
    end
  end

  def test_a_failing_handler_does_not_end_the_session
    connect(agent { on_prompt { |turn| turn.text == "bad" ? raise("secret") : turn.say("fine") } }) do |client|
      session = client.new_session
      assert_raises(SimpleAcp::InternalError) { session.prompt("bad") }
      assert_equal "fine", session.prompt("good").text
      assert_equal ["secret"], @errors.map(&:message)
    end
  end

  def test_an_agent_can_require_sign_in
    locked = agent { on_new_session { raise SimpleAcp::AuthRequired, "Please sign in" } }
    connect(locked) { |client| assert_raises(SimpleAcp::AuthRequired) { client.new_session } }
  end

  def test_a_bad_answer_is_reported_to_the_author
    connect(agent { on_list_sessions { { sessions: [{ nope: 1 }] } } }) do |client|
      assert_raises(SimpleAcp::InternalError) { client.sessions.to_a }
      assert_match(%r{session/list handler returned a bad answer}, @errors.first.message)
    end
  end

  def test_tool_calls_report_progress_results_and_failures
    worker = agent do
      on_prompt do |turn|
        turn.tool_call("Read", kind: :read, locations: "/a") { "contents" }
        turn.tool_call("Edit", kind: :edit) { |call| call.diff("/a", "x", "y"); nil }
        turn.tool_call("Break") { raise ArgumentError, "broke" } rescue nil
      end
    end
    connect(worker) do |client|
      calls = client.new_session.prompt("go").tool_calls.values
      assert_equal %w[completed completed failed], calls.map { it[:status] }
      assert_equal "contents", calls[0][:content].first.dig(:content, :text)
      assert_equal "y", calls[1][:content].first[:new_text]
      assert_equal "broke", calls[2][:content].first.dig(:content, :text)
    end
  end

  def test_plans_thoughts_and_commands
    planner = agent do
      on_prompt do |turn|
        turn.think "hmm"
        turn.plan("One" => :completed, "Two" => nil)
        turn.session.commands(test: "Run tests")
      end
    end
    connect(planner) do |client|
      session = client.new_session
      reply = session.prompt("x")
      assert_equal "hmm", reply.thoughts
      assert_equal %w[completed pending], reply.plan.map(&:status)
      assert_equal ["test"], session.commands.map(&:name)
    end
  end

  def test_gated_updates_need_the_client
    noticer = agent { on_prompt { |turn| turn.update(:notice, title: "Hi", severity: "info"); turn.say("sent") } }
    connect(noticer) { |client| assert_raises(SimpleAcp::InternalError) { client.new_session.prompt("x") } }
    connect(noticer, capabilities: { session: { notices: {} } }) do |client|
      assert_equal "sent", client.new_session.prompt("x").text
    end
  end

  def test_loading_replays_and_reopens
    saved = agent do
      on_load_session { |session| session.replay_user("old question"); session.say("old answer"); nil }
      on_prompt { |turn| turn.say("in #{turn.session.id}") }
    end
    connect(saved) do |client|
      updates = []
      session = client.load_session("s1") { updates << it.content.text }
      assert_equal ["old question", "old answer"], updates
      assert_equal "in s1", session.prompt("x").text
    end
  end

  def test_extensions_both_ways
    extended = agent do
      on_extension("_x/double") { |params| { "n" => params["n"] * 2 } }
    end
    connect(extended) { |client| assert_equal({ "n" => 4 }, client.call_extension("_x/double", { "n" => 2 })) }
    assert_raises(ArgumentError) { agent.on_extension("double") { nil } }
  end

  def test_config_options
    options = ->(value) { [{ type: :select, id: "model", name: "Model", current_value: value, options: [{ value: "a", name: "A" }, { value: "b", name: "B" }] }] }
    choosy = agent do
      on_new_session { { config_options: options.("a") } }
      on_set_config_option { |_session, request| { config_options: options.(request.value) } }
    end
    connect(choosy) do |client|
      session = client.new_session
      assert_equal "a", session.config_options.first.current_value
      session.set(:model, :b)
      assert_equal "b", session.config_options.first.current_value
    end
  end

  def test_closing_a_session
    closing = agent { on_close_session { nil }; on_prompt { nil } }
    connect(closing) do |client|
      session = client.new_session
      session.close
      assert_raises(SimpleAcp::ResourceNotFound) { session.prompt("x") }
    end
  end
end

# frozen_string_literal: true

require "test_helper"

# Runs every Ruby example in the README exactly as printed.
class ReadmeTest < AcpTest
  ROOT   = File.expand_path("../..", __dir__)
  README = File.read(File.join(ROOT, "README.md"))
  BLOCKS = README.scan(/^```ruby\n(.*?)^```$/m).flatten.freeze

  # The one example that contains the text.
  def example(text)
    found = BLOCKS.select { it.include?(text) }
    assert_equal 1, found.size, "examples with #{text.inspect}"
    found.first
  end

  # Runs an example with these variables, returning its value and output.
  def evaluate(code, **variables)
    scope = binding
    variables.each { |name, value| scope.local_variable_set(name, value) }
    value = nil
    output, = capture_io { value = scope.eval(code) }
    [value, output]
  end

  # Runs the block with a program of this name on the PATH.
  def program(name, code)
    Dir.mktmpdir do |dir|
      path = File.join(dir, name)
      File.write(path, "#!#{RbConfig.ruby} -I#{ROOT}/lib\n#{code.sub(/\A#!.*\n/, "")}", perm: 0o755)
      old = ENV.fetch("PATH")
      ENV["PATH"] = "#{dir}:#{old}"
      yield dir
    ensure
      ENV["PATH"] = old
    end
  end

  def test_every_example_is_tested
    assert_equal 9, BLOCKS.size, "add a test for the new example"
  end

  def test_the_first_agent
    program("echo-agent", example('agent("echo"')) do
      SimpleAcp.connect("echo-agent") { |client| assert_equal "You said: hi", client.new_session.prompt("hi").text }
    end
  end

  def test_the_longer_agent
    fixer = agent.tap { it.instance_eval(example("Looking at the config first")) }
    Dir.mktmpdir do |dir|
      File.write("#{dir}/config.yml", "port: 80\n")
      File.write("#{dir}/Rakefile", "task(:test) { abort 'bad port' unless File.read('config.yml').include?('8080') }")
      { reject: /The tests fail:.*bad port/m, allow: /\ADone\.\z/ }.each do |permission, answer|
        connect(fixer, files: true, terminals: true, permission:) do |client|
          assert_match answer, client.new_session(cwd: dir).prompt("fix").text
        end
      end
      assert_equal "port: 8080\n", File.read("#{dir}/config.yml")
    end
  end

  def test_saved_sessions
    keeper, = evaluate("#{example("keeper = ").sub("SAVED =", "saved =").gsub("SAVED", "saved")}\nkeeper")
    id = connect(keeper) { |client| client.new_session.tap { it.prompt("one") }.id }
    connect(keeper) do |client|
      assert_equal [id], client.sessions.map(&:session_id).to_a
      replayed = []
      session = client.load_session(id) { replayed << it.content.text }
      assert_equal ["one"], replayed
      assert_equal "I have 2 so far.", session.prompt("two").text
    end
  end

  def test_your_own_files_object
    files = Object.new
    def files.read_text_file(request, session) = { content: "#{request.path} in #{session.cwd}" }
    reader = agent { on_prompt { |turn| turn.say "#{turn.read_file("a")} #{turn.session.client.supports?(:fs, :write_text_file)}" } }
    connect(reader, files:) { |client| assert_equal "/a in / false", client.new_session(cwd: "/").prompt("x").text }
  end

  def test_client_calls_named_exist
    %i[sessions load_session resume_session supports? authenticate auth_methods close].each { assert_includes SimpleAcp::Client.instance_methods(false), it }
    %i[mode= modes commands cancel set config_options].each { assert_includes SimpleAcp::Client::Session.instance_methods(false), it }
  end

  def test_driving_an_agent
    program("claude-agent-acp", example('agent("echo"')) do
      _, output = evaluate(example("What does this project do?"))
      assert_equal "You said: What does this project do?\n", output
    end
  end

  def test_following_along
    busy = agent { on_prompt { |turn| turn.tool_call("Look", kind: :read) { nil }; turn.say "fixed" } }
    connect(busy) do |client|
      calls, output = evaluate(example("Fix the failing test"), session: client.new_session)
      assert_equal "[read] Look\nfixed", output
      assert_equal "completed", calls.values.first[:status]
    end
  end

  def test_the_options
    asking = <<~RUBY
      require "simple_acp"
      SimpleAcp.agent("mine") do
        on_prompt do |turn|
          kinds = %i[read edit].map { |kind| turn.ask_permission(turn.tool_call("x", kind:)).allowed? }
          git   = turn.run("git", "--version").success?
          other = (turn.run("ls") && true rescue "refused")
          turn.say [kinds, git, other, turn.session.client.supports?(:fs, :write_text_file)].inspect
        end
      end.run
    RUBY
    program("my-agent", asking) do
      client, = evaluate(example('connect("my-agent"'))
      assert_equal '[[true, false], true, "refused", true]', client.new_session.prompt("x").text
    ensure
      client&.close
    end
  end

  def test_content
    viewer = agent do
      accepts :image
      on_prompt { |turn| turn.say turn.prompt.map(&:type).join(" ") }
    end
    Dir.mktmpdir do |dir|
      File.binwrite("#{dir}/screen.png", "x")
      code = example("What is wrong here?").sub("screen.png", "#{dir}/screen.png")
      connect(viewer) { |client| assert_equal "text image resource_link", evaluate(code, session: client.new_session).first.text }
    end
  end

  def test_checking_values
    error = assert_raises(SimpleAcp::InvalidParams) { evaluate(example(":bored")) }
    assert_match(/PromptResponse.stop_reason: expected one of end_turn, max_tokens, .*, got "bored"/, error.message)
  end

  def test_testing
    echo = agent { on_prompt { |turn| turn.say "You said: #{turn.text}" } }
    evaluate(example("simple_acp/testing"), agent: echo)
  end

  def test_the_docs_home_page_repeats_the_readme
    links = ["docs/assets/", "(LICENSE.txt)"], ["assets/", "(https://github.com/MadBomber/simple_acp/blob/main/LICENSE.txt)"]
    assert_equal links.first.zip(links.last).reduce(README) { |text, (from, to)| text.gsub(from, to) },
                 File.read(File.join(ROOT, "docs/index.md"))
  end

  def test_every_handler_and_call_named_exists
    README.scan(/`on_(\w+)/).flatten.uniq.each do |name|
      assert_respond_to agent, "on_#{name}" unless %w[update cancel].include?(name)
    end
    %i[say think plan tool_call update ask_permission ask read_file write_file run cancelled? on_cancel].each do |name|
      assert_includes SimpleAcp::Agent::Turn.instance_methods(false), name
    end
    documented = README.scan(/`on_(\w+)/).flatten.map(&:to_sym)
    assert_empty SimpleAcp::Agent::HANDLERS.keys - documented
  end
end

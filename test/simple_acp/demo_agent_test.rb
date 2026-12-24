# frozen_string_literal: true

require "test_helper"
require_relative "../../examples/demo_agent"

class DemoAgentTest < AcpTest
  def demo(**, &)
    Dir.mktmpdir do |dir|
      @dir = File.realpath(dir)
      File.write("#{@dir}/README.md", "first\nsecond\n")
      connect(DemoAgent.new(name: "demo").tap { it.pace = 0.01 }, files: true, terminals: true, permission: :allow, **) do |client|
        yield client.new_session(cwd: @dir)
      end
    end
  end

  def test_every_command
    demo do |session|
      assert_match(%r{hello.*/plan}m, session.prompt("hello").text)
      assert_equal DemoAgent::COMMANDS.keys.map(&:to_s), session.commands.map(&:name)
      assert_match(/simple_acp.*readTextFile/m, session.prompt("/client").text)
      assert_match(/first\nsecond/, session.prompt("/read").text)
      assert_match(/^Wrote/, session.prompt("/edit").text)
      assert_path_exists "#{@dir}/simple_acp_demo.txt"
      assert_match(/status 3/, session.prompt("/run exit 3").text)
      assert_equal %w[completed] * 3, session.prompt("/plan").plan.map(&:status)
      assert_empty @errors
    end
  end

  def test_saying_no
    demo(permission: :reject) do |session|
      ["/edit", "/run ls"].each { |command| assert_match(/You said no/, session.prompt(command).text) }
      refute_path_exists "#{@dir}/simple_acp_demo.txt"
    end
  end

  def test_an_editor_without_files
    demo(files: false) { |session| assert_match(/does not support/, session.prompt("/read").text) }
  end

  def test_stopping
    demo { |session| assert_predicate session.prompt("/wait") { session.cancel }, :cancelled? }
  end
end

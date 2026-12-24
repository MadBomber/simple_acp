# frozen_string_literal: true

require "test_helper"

class CLITest < AcpTest
  ECHO = ["--", RbConfig.ruby, File.expand_path("../../examples/echo_agent.rb", __dir__)].freeze

  def cli(*argv)
    out = StringIO.new
    err = StringIO.new
    [SimpleAcp::CLI.new(out:, err:).run(argv), out.string, err.string]
  end

  def test_help_is_shown_with_no_arguments_and_when_asked
    [[], ["-h"], ["--help"]].each do |argv|
      status, out, = cli(*argv)
      assert_equal 0, status
      assert_match(/Usage:.*--allow/m, out)
    end
  end

  def test_mistakes
    assert_equal 2, cli("ask", "no agent").first
    assert_equal 2, cli("dance", *ECHO).first
    assert_equal 1, cli("--nope").first
    status, _, err = cli("ask", "x", "--", "no-such-agent-here")
    assert_equal 1, status
    assert_match(/Cannot start no-such-agent-here/, err)
  end

  def test_ask = assert_equal([0, "hello\n", ""], cli("ask", "hello", *ECHO))
  def test_inspect = assert_match(/Agent: echo 1.0/, cli("inspect", *ECHO)[1])
  def test_version = assert_equal("simple_acp #{SimpleAcp::VERSION}\n", cli("--version")[1])
end

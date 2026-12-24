# frozen_string_literal: true

require "test_helper"

class ServicesTest < AcpTest
  Session = Struct.new(:roots, :cwd)

  def setup
    @dir     = File.realpath(Dir.mktmpdir)
    @outside = File.realpath(Dir.mktmpdir)
    @session = Session.new([@dir], @dir)
    @files   = SimpleAcp::Files.new
  end

  def teardown = FileUtils.rm_rf([@dir, @outside])

  def read(path, **) = @files.read_text_file(V1::ReadTextFileRequest.new(session_id: "s", path:, **), @session)[:content]
  def write(path, content = "x", files: @files) = files.write_text_file(V1::WriteTextFileRequest.new(session_id: "s", path:, content:), @session)

  def test_files_are_read_whole_or_in_part
    File.write("#{@dir}/a", "1\n2\n3\n")
    assert_equal "1\n2\n3\n", read("#{@dir}/a")
    assert_equal "2\n", read("#{@dir}/a", line: 2, limit: 1)
    assert_raises(SimpleAcp::ResourceNotFound) { read("#{@dir}/none") }
  end

  def test_writing_makes_directories
    write("#{@dir}/new/deep/file", "é")
    assert_equal "é", read("#{@dir}/new/deep/file")
  end

  def test_nothing_outside_the_roots
    File.write("#{@outside}/secret", "s")
    File.symlink(@outside, "#{@dir}/link")
    File.symlink("#{@outside}/not-yet", "#{@dir}/dangling")
    ["#{@outside}/secret", "#{@dir}/../#{File.basename(@outside)}/secret", "#{@dir}/link/secret", "#{@dir}x"].each do |path|
      assert_raises(SimpleAcp::InvalidRequest, path) { read(path) }
      assert_raises(SimpleAcp::InvalidRequest, path) { write(path) }
    end
    assert_raises(SimpleAcp::InvalidRequest) { write("#{@dir}/dangling") }
    assert_raises(SimpleAcp::InvalidParams) { read("relative") }
    refute_path_exists "#{@outside}/not-yet"
  end

  def test_protected_and_read_only
    assert_raises(SimpleAcp::InvalidRequest) { write("#{@dir}/.git/hooks/pre-commit") }
    assert_raises(SimpleAcp::InvalidRequest) { write("#{@dir}/.GIT/config") }
    assert_raises(SimpleAcp::InvalidRequest) { write("#{@dir}/a", files: SimpleAcp::Files.new(write: false)) }
  end

  def test_an_agent_uses_files_through_the_client
    copier = agent { on_prompt { |turn| turn.write_file("b", turn.read_file("a").upcase) } }
    File.write("#{@dir}/a", "text")
    connect(copier, files: true) { |client| client.new_session(cwd: @dir).prompt("x") }
    assert_equal "TEXT", File.read("#{@dir}/b")
    connect(copier, files: :read_only) do |client|
      assert_raises(SimpleAcp::InternalError) { client.new_session(cwd: @dir).prompt("x") }
      assert_instance_of SimpleAcp::Unsupported, @errors.first
    end
  end

  def test_an_agent_runs_commands_through_the_client
    result = nil
    runner = agent { on_prompt { |turn| result = turn.run("sh", "-c", "echo $X; pwd; exit 4", env: { X: 1 }) } }
    connect(runner, terminals: true) { |client| client.new_session(cwd: @dir).prompt("x") }
    assert_equal ["1\n#{@dir}\n", 4, false], [result.output, result.exit_code, result.success?]
  end

  # The longer agent in the README.
  def test_the_readme_agent
    File.write("#{@dir}/config.yml", "port: 80\n")
    fixer = agent do
      on_prompt do |turn|
        turn.plan("Read the config" => :in_progress, "Fix the port" => :pending)
        text = turn.tool_call("Read config.yml", kind: :read) { turn.read_file("config.yml") }
        turn.tool_call("Change the port", kind: :edit) do |call|
          call.diff("#{turn.session.cwd}/config.yml", text, text.sub("80", "8080"))
          next "Not allowed" unless call.ask_permission.allowed?

          turn.write_file("config.yml", text.sub("80", "8080"))
        end
        result = turn.run("grep", "8080", "config.yml")
        turn.say result.success? ? "Done." : "Failed"
      end
    end
    [[:reject, "Failed"], [:allow, "Done."]].each do |permission, answer|
      connect(fixer, files: true, terminals: true, permission:) do |client|
        assert_equal answer, client.new_session(cwd: @dir).prompt("fix").text
      end
    end
    assert_equal "port: 8080\n", File.read("#{@dir}/config.yml")
  end

  def test_commands_can_be_refused
    runner = agent { on_prompt { |turn| turn.run("touch", "made") } }
    refuse = SimpleAcp::Terminals.new { |request| request.command != "touch" }
    connect(runner, terminals: refuse) do |client|
      assert_raises(SimpleAcp::InvalidRequest) { client.new_session(cwd: @dir).prompt("x") }
    end
    refute_path_exists "#{@dir}/made"
  end

  def test_output_is_cut_at_a_character
    terminal = SimpleAcp::Terminals::Terminal.new("printf", ["ééé"], env: {}, cwd: @dir, limit: 3)
    terminal.wait
    assert_equal ["é", true], [terminal.output, terminal.truncated]
  end

  def test_content_helpers
    File.binwrite("#{@dir}/a b.png", "\x89")
    image = SimpleAcp::Content.image("#{@dir}/a b.png")
    assert_equal ["image/png", "iQ=="], [image.mime_type, image.data]
    assert_equal "file://#{@dir}/a%20b.png", SimpleAcp::Content.link("#{@dir}/a b.png").uri
    assert_raises(ArgumentError) { SimpleAcp::Content.image("x.txt") }
    assert_equal %w[a b], SimpleAcp::Content.wrap(["a", { type: :text, text: "b" }]).map(&:text)
  end
end

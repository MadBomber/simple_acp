# frozen_string_literal: true

require "optparse"
require "simple_acp"

module SimpleAcp
  # The simple_acp command: tries out any agent from a terminal.
  class CLI
    USAGE = <<~TEXT
      Usage:
        simple_acp ask [options] "PROMPT" -- AGENT [ARGS...]
        simple_acp inspect -- AGENT [ARGS...]

      ask      sends one prompt and streams the answer
      inspect  shows what an agent supports, and its models and other options

      Examples:
        simple_acp inspect -- claude-agent-acp
        simple_acp ask --set model=opus "Explain this project" -- claude-agent-acp

      Options:
    TEXT

    def initialize(out: $stdout, err: $stderr)
      @out     = out
      @err     = err
      @options = { cwd: Dir.pwd, permission: :reject, settings: {} }
    end

    # @return [Integer] the exit status
    def run(argv)
      words, command = split(argv)
      parser.parse!(words)
      return usage(0) if @options[:help] || argv.empty?
      return version if @options[:version]

      case words
      in ["inspect"] if command.any? then inspect_agent(command)
      in ["ask", prompt] if command.any? then ask(prompt, command)
      else usage(2)
      end
    rescue OptionParser::ParseError, Error => e
      @err.puts "simple_acp: #{e.detailed_message(highlight: false).sub(/ \(SimpleAcp::\w+\)/, "")}"
      1
    end

    # Divides the arguments at the first "--".
    def split(argv)
      index = argv.index("--") or return [argv.dup, []]
      [argv[0...index], argv[(index + 1)..]]
    end

    private

    def parser
      @parser ||= OptionParser.new(USAGE) do |on|
        on.on("--cwd DIR", "directory the agent works in") { @options[:cwd] = it }
        on.on("--allow", "approve everything the agent asks for (default: reject)") { @options[:permission] = :allow }
        on.on("--set NAME=VALUE", "set one of the agent's options, e.g. model=opus") do |pair|
          name, value = pair.split("=", 2)
          raise OptionParser::InvalidArgument, pair unless value

          @options[:settings][name] = value
        end
        on.on("--version", "show the version") { @options[:version] = true }
        on.on("-h", "--help", "show this help") { @options[:help] = true }
      end
    end

    def usage(status)
      (status.zero? ? @out : @err).puts parser.help
      status
    end

    def version
      @out.puts "simple_acp #{VERSION}"
      0
    end

    def connect(command, &) = SimpleAcp.connect(*command, permission: @options[:permission], &)

    def ask(prompt, command)
      connect(command) do |client|
        session = client.new_session(cwd: @options[:cwd])
        @options[:settings].each { |name, value| session.set(name, value) }
        reply = session.prompt(prompt) { show(it) }
        @out.puts
        next 0 if reply.stop_reason == "end_turn"

        @err.puts "Stopped: #{reply.stop_reason}"
        1
      end
    end

    def show(update)
      case update
      when V1::SessionUpdate::AgentMessageChunk
        @out.print Content.to_text([update.content])
        @out.flush
      when V1::SessionUpdate::ToolCall then @err.puts "[#{update.kind || "tool"}] #{update.title}"
      end
    end

    def inspect_agent(command)
      connect(command) do |client|
        info = client.agent_info
        @out.puts "Agent: #{[info&.title || info&.name || command.first, info&.version].compact.join(" ")}"
        @out.puts "Capabilities:", capability_lines(client.agent_capabilities.to_h).map { "  #{it}" }
        @out.puts "Sign-in methods:", client.auth_methods.map { "  #{it.id}: #{it.name}" } if client.auth_methods.any?
        show_options(client.new_session(cwd: @options[:cwd]))
      end
      0
    end

    # The names of everything switched on, e.g. "session_capabilities.list".
    def capability_lines(tree, prefix = nil)
      tree.flat_map do |name, value|
        path = [prefix, name].compact.join(".")
        case value
        when Hash
          inner = capability_lines(value, path)
          inner.empty? && prefix ? [path] : inner
        when true then [path]
        else []
        end
      end
    end

    def show_options(session)
      session.config_options.each do |option|
        @out.puts "Option #{option.id} (#{option.name}), now #{option.current_value}"
        choices(option).each { @out.puts "  #{it.value}: #{it.name}" }
      end
    rescue AuthRequired
      @out.puts "Sign in to see the agent's options."
    end

    def choices(option)
      return [] unless option.is_a?(V1::SessionConfigOption::Select)

      option.options.flat_map { it.is_a?(V1::SessionConfigSelectGroup) ? it.options : [it] }
    end
  end
end

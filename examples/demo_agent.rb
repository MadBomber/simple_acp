#!/usr/bin/env ruby
# frozen_string_literal: true

# Shows each feature of the protocol in an editor. It uses no AI model.
# See docs/zed.md for how to run it in Zed.
require_relative "../lib/simple_acp"

class DemoAgent < SimpleAcp::Agent
  COMMANDS = {
    client: "Show what this editor supports",
    plan:   "Show thoughts and a plan that fills in",
    read:   "Read a file through the editor: /read README.md",
    edit:   "Ask permission, then write simple_acp_demo.txt",
    run:    "Run a command in the editor's terminal: /run ls",
    wait:   "Count slowly, so you can try the stop button"
  }.freeze

  # Seconds between the steps of /plan and /wait.
  attr_writer :pace

  def new_session(session)
    session.commands(**COMMANDS)
    nil
  end

  def prompt(turn)
    name, argument = turn.text.strip.delete_prefix("/").split(" ", 2)
    return help(turn) unless COMMANDS.key?(name&.to_sym)

    send(:"show_#{name}", turn, argument)
  rescue SimpleAcp::Unsupported => e
    turn.say "#{e.message}."
  end

  private

  def pace = @pace || 0.8

  def help(turn)
    turn.say "You said: #{turn.text}\n\nTry one of these:\n\n"
    COMMANDS.each { |name, text| turn.say "- `/#{name}` #{text}\n" }
  end

  def show_client(turn, _)
    info = turn.session.client.client_info
    turn.say "#{info&.name || "Unknown editor"} #{info&.version}\n\n```json\n"
    turn.say "#{JSON.pretty_generate(turn.session.client.client_capabilities.to_wire)}\n```\n"
  end

  def show_plan(turn, _)
    steps = %w[Look Think Answer]
    turn.think "I will take this one step at a time."
    (0..steps.size).each do |done|
      turn.plan(steps.each_with_index.to_h { |step, i| [step, status(i, done)] })
      sleep pace
    end
    turn.say "All three steps are done."
  end

  def status(index, done)
    return :completed if index < done

    index == done ? :in_progress : :pending
  end

  def show_read(turn, path)
    path ||= "README.md"
    text = turn.tool_call("Read #{path}", kind: :read) { turn.read_file(path, limit: 10) }
    turn.say "The first lines of #{path}:\n\n```\n#{text}\n```\n"
  end

  def show_edit(turn, _)
    path = File.join(turn.session.cwd, "simple_acp_demo.txt")
    text = "Written by the simple_acp demo at #{Time.now}\n"
    written = turn.tool_call("Write simple_acp_demo.txt", kind: :edit, locations: path) do |call|
      call.diff(path, nil, text)
      next unless call.ask_permission.allowed?

      turn.write_file(path, text)
      true
    end
    turn.say written ? "Wrote #{path}." : "You said no, so nothing was written."
  end

  def show_run(turn, command)
    command ||= "ls"
    result = turn.tool_call("Run #{command}", kind: :execute) do |call|
      next unless call.ask_permission.allowed?

      turn.run("sh", "-c", command, call:)
    end
    turn.say result ? "It ended with status #{result.exit_code}." : "You said no, so nothing was run."
  end

  def show_wait(turn, _)
    30.times do |n|
      turn.say "#{n + 1} "
      sleep pace
    end
  end
end

DemoAgent.new(name: "simple_acp_demo", title: "simple_acp demo", version: SimpleAcp::VERSION).run if $PROGRAM_NAME == __FILE__

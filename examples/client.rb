#!/usr/bin/env ruby
# frozen_string_literal: true

# Asks an agent one question. Usage: ruby examples/client.rb [COMMAND...]
require_relative "../lib/simple_acp"

command = ARGV.empty? ? ["ruby", File.join(__dir__, "echo_agent.rb")] : ARGV

SimpleAcp.connect(*command) do |client|
  puts "Agent: #{client.agent_info&.name}"
  puts client.new_session.prompt("Reply with only the word OK").text
end

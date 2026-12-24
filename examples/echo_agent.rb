#!/usr/bin/env ruby
# frozen_string_literal: true

# The smallest agent. Point an editor at this file, or run examples/client.rb.
require_relative "../lib/simple_acp"

SimpleAcp.agent("echo", version: "1.0") do
  on_prompt do |turn|
    turn.text.split(/(?<= )/).each { |word| turn.say(word) }
  end
end.run

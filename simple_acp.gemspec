# frozen_string_literal: true

require_relative "lib/simple_acp/version"

Gem::Specification.new do |spec|
  spec.name    = "simple_acp"
  spec.version = SimpleAcp::VERSION
  spec.authors = ["Dewayne VanHoozer"]
  spec.email   = ["dvanhoozer@gmail.com"]

  spec.summary     = "The Agent Client Protocol (ACP) for Ruby"
  spec.description = "Write AI agents that editors such as Zed can run, and drive agents such as Claude Code " \
                     "from Ruby. Typed messages built from the official schema, no runtime dependencies."
  spec.homepage    = "https://github.com/madbomber/simple_acp"
  spec.license     = "Apache-2.0"
  spec.required_ruby_version = ">= 4.0"

  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"]   = "#{spec.homepage}/blob/main/CHANGELOG.md"

  spec.files = Dir.chdir(__dir__) { Dir["lib/**/*.rb", "schema/*.json", "exe/*", "README.md", "CHANGELOG.md", "LICENSE.txt"] }
  spec.bindir        = "exe"
  spec.executables   = ["simple_acp"]
  spec.require_paths = ["lib"]
end

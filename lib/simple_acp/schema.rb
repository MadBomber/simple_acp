# frozen_string_literal: true

require "json"
require_relative "schema/names"
require_relative "schema/types"
require_relative "schema/model"
require_relative "schema/compiler"

module SimpleAcp
  # Turns the official ACP schema.json into Ruby classes.
  module Schema
    DIRECTORY = File.expand_path("../../schema", __dir__)

    # One protocol method: which side answers it, and its message classes.
    # A notification has no response class.
    Route = Data.define(:method, :side, :request, :response) do
      def notification? = response.nil?
    end

    def self.load(path) = Compiler.new(JSON.parse(File.read(path, encoding: "UTF-8"))).namespace
  end

  # Every type of protocol version 1: V1::PromptRequest, V1::ContentBlock::Text, ...
  V1 = Schema.load(File.join(Schema::DIRECTORY, "v1.json"))
end

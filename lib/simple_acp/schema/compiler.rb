# frozen_string_literal: true

module SimpleAcp
  module Schema
    # Builds a module of classes from a JSON Schema's $defs: objects become
    # Model classes, tagged unions become a Union module holding one class per
    # variant, and string enums become a module of constants.
    class Compiler
      # The JSON-RPC envelopes, which Connection handles itself.
      ENVELOPES = /\A(Agent|Client)(Request|Response|Notification)\z/

      attr_reader :namespace

      def initialize(schema)
        @defs      = schema.fetch("$defs")
        @types     = {}
        @routes    = {}
        @namespace = Module.new
        names = @defs.keys.grep_v(ENVELOPES)
        names.each { type(it) }
        routes = names.filter_map { route(it) }.to_h { [it.method, it] }.freeze
        @namespace.define_singleton_method(:routes) { routes }
      end

      # The type of a named definition.
      def type(name)
        @types[name] ||= define(name, @defs.fetch(name))
      end

      private

      def define(name, node)
        return union(name, node) if union?(node)
        return publish(name, model(node)) if object?(node)

        compiled = compile(node)
        publish(name, enum_module(compiled)) if compiled.is_a?(Types::Enum) && compiled.values.first.is_a?(String)
        compiled
      end

      def publish(name, value) = @namespace.const_set(name, value)

      def route(name)
        node   = @defs[name]
        method = node["x-method"] or return
        return if name.end_with?("Response")

        response = name.end_with?("Request") ? @namespace.const_get(name.sub(/Request\z/, "Response")) : nil
        Route.new(method:, side: node["x-side"].to_sym, request: @namespace.const_get(name), response:)
      end

      # --- plain types -------------------------------------------------------

      def compile(node)
        return Types::Any.new if node == true || node.empty?
        return Types::Reference.new(node["$ref"].split("/").last, self) if node["$ref"]
        return compile(node["allOf"].first) if node["allOf"] && !node["properties"]

        branches = node["anyOf"] || node["oneOf"]
        return compile_branches(branches) if branches
        return Types::Enum.new([node["const"]]) if node.key?("const")

        compile_primitive(node)
      end

      def compile_branches(branches)
        null, rest = branches.partition { it["type"] == "null" }
        consts, others = rest.partition { it.key?("const") }
        inner =
          if consts.any? then Types::Enum.new(consts.map { it["const"] }, open: others.any?)
          elsif rest.one? then compile(rest.first)
          else Types::Choice.new(rest.map { compile(it) })
          end
        null.any? ? Types::Nullable.new(inner) : inner
      end

      def compile_primitive(node)
        names = Array(node["type"])
        return Types::Any.new if names.empty?

        types = (names - ["null"]).map { primitive(it, node) }
        inner = types.one? ? types.first : Types::Choice.new(types)
        names.include?("null") ? Types::Nullable.new(inner) : inner
      end

      def primitive(name, node)
        case name
        when "array"
          Types::List.new(compile(node["items"] || {}), skip_invalid: node["x-deserialize-skip-invalid-items"])
        when "object"
          return model(node) if node["properties"]

          extra = node["additionalProperties"]
          Types::Dictionary.new(extra.is_a?(Hash) ? compile(extra) : Types::Any.new)
        else Types::Scalar.new(name)
        end
      end

      def enum_module(enum)
        Module.new do
          enum.values.each { const_set(it.upcase.tr("-", "_"), it) }
          define_singleton_method(:values) { enum.values }
        end
      end

      # --- objects -----------------------------------------------------------

      def object?(node) = node["type"] == "object" && !node["additionalProperties"].is_a?(Hash)

      def model(node) = Model.define(fields(node).values, description: node["description"])

      # Every property of an object, including those of the definitions it
      # extends. Properties of nested alternatives are all optional.
      def fields(node)
        node   = @defs.fetch(node["$ref"].split("/").last) if node["$ref"]
        result = {}
        (node["allOf"] || []).each { result.merge!(fields(it)) }
        (node["anyOf"] || node["oneOf"] || []).each do |branch|
          fields(branch).each { |name, field| result[name] ||= field.with(required: false, const: nil) }
        end
        required = node["required"] || []
        (node["properties"] || {}).each do |wire, property|
          result[wire] = field(wire, property, required.include?(wire))
        end
        result
      end

      def field(wire, node, required)
        node = {} if node == true
        Field.new(name: wire == "_meta" ? :meta : Names.snake(wire), wire:, type: compile(node), required:,
                  default: node["default"], const: node["const"],
                  lenient: node["x-deserialize-default-on-error"] == true,
                  null_default: node["x-deserialize-default-on-null"] == true)
      end

      # --- unions ------------------------------------------------------------

      def union?(node)
        branches = node["oneOf"] || node["anyOf"] or return false
        branches.all? { object_like?(it) }
      end

      def object_like?(node)
        return object_like?(@defs.fetch(node["$ref"].split("/").last)) if node["$ref"]
        return true if node["type"] == "object"

        node["allOf"]&.all? { object_like?(it) } || false
      end

      def union(name, node)
        shared = fields(node.except("anyOf", "oneOf"))
        union  = Union.new(name)
        publish(name, union)
        (node["oneOf"] || node["anyOf"]).each do |branch|
          all = shared.merge(fields(branch))
          tag = branch["properties"]&.find { |_, property| property.is_a?(Hash) && property.key?("const") }
          variant = Model.define(all.values, description: branch["description"])
          union.add(variant_name(branch, tag), variant, tag: tag && [tag[0], tag[1]["const"]])
        end
        union
      end

      def variant_name(branch, tag)
        Names.constant(tag ? tag[1]["const"].to_s : branch["title"] || branch["allOf"].first["$ref"].split("/").last)
      end
    end

    # A message that takes one of several shapes, usually told apart by a tag:
    #
    #   V1::ContentBlock.new(type: :text, text: "hi") # => a V1::ContentBlock::Text
    #   V1::ContentBlock === block                    # => true for any variant
    class Union < Module
      attr_reader :variants

      def initialize(name)
        super()
        @label    = name
        @variants = {}
        @untagged = []
      end

      def add(name, variant, tag:)
        const_set(name, variant)
        variant.include(self)
        tag ? (@variants[tag] = variant) : (@untagged << variant)
      end

      def new(**values) = cast(values)

      def from_wire(hash) = cast(hash, @label, wire: true)

      def cast(value, path = @label, wire: false)
        return value if value.is_a?(self)

        Types.fail!(path, @label, value) unless value.is_a?(Hash)
        tagged = @variants.find { |(name, const), _| tag_value(value, name, wire) == const }
        return tagged.last.cast(value, path, wire:) if tagged

        untagged(value, path, wire)
      end

      def fallback = nil

      private

      def tag_value(hash, name, wire)
        return hash[name] if wire

        key   = Names.snake(name)
        value = hash.fetch(key) { hash[key.to_s] }
        value.is_a?(Symbol) ? value.to_s : value
      end

      def untagged(value, path, wire)
        errors = @untagged.map do |variant|
          return variant.cast(value, path, wire:)
        rescue InvalidParams => e
          e
        end
        raise errors.first if errors.any?

        name = @variants.keys.first.first
        raise InvalidParams, "#{path}: #{name} must be one of #{@variants.keys.map(&:last).join(", ")}"
      end
    end
  end
end

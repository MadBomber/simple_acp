# frozen_string_literal: true

module SimpleAcp
  module Schema
    # Each type answers `cast(value, path, wire:)`, which returns the Ruby value
    # or raises InvalidParams naming the path. `wire: true` reads JSON from the
    # other side; `wire: false` reads what a Ruby caller wrote, so symbols and
    # snake_case hashes are welcome.
    module Types
      module_function

      def fail!(path, expected, value)
        raise InvalidParams, "#{path}: expected #{expected}, got #{value.inspect[0, 80]}"
      end

      # Turns a cast value back into plain JSON data.
      def dump(value)
        case value
        when Model then value.to_wire
        when Array then value.map { dump(it) }
        when Hash  then value.to_h { |key, item| [key.to_s, dump(item)] }
        when Symbol then value.to_s
        else value
        end
      end

      # Anything at all.
      class Any
        def cast(value, _path, wire: false) = wire ? value : Types.dump(value)
        def fallback = nil
      end

      # A string, integer, number, boolean or null.
      class Scalar
        CLASSES = { "string" => [String], "integer" => [Integer], "number" => [Numeric],
                    "boolean" => [TrueClass, FalseClass], "null" => [NilClass] }.freeze

        def initialize(name)
          @name    = name
          @classes = CLASSES.fetch(name)
        end

        def cast(value, path, wire: false)
          value = value.to_s if !wire && @name == "string" && (value.is_a?(Symbol) || value.respond_to?(:to_path))
          return value if @classes.any? { it === value }

          Types.fail!(path, @name, value)
        end

        def fallback = nil
      end

      # One of a fixed set of values. An open enum also takes unknown strings,
      # because later protocol versions may add some.
      class Enum
        attr_reader :values

        def initialize(values, open: false)
          @values = values.freeze
          @open   = open
        end

        def cast(value, path, wire: false)
          value = value.to_s if !wire && value.is_a?(Symbol)
          return value if @values.include?(value) || (@open && value.is_a?(@values.first.class))

          Types.fail!(path, "one of #{@values.join(", ")}", value)
        end

        def fallback = nil
      end

      # A value that may also be null.
      class Nullable
        def initialize(type) = @type = type
        def cast(value, path, wire: false) = value.nil? ? nil : @type.cast(value, path, wire:)
        def fallback = nil
      end

      # An array. `skip_invalid` drops bad items from the other side.
      class List
        def initialize(item, skip_invalid: false)
          @item         = item
          @skip_invalid = skip_invalid
        end

        def cast(value, path, wire: false)
          Types.fail!(path, "array", value) unless value.is_a?(Array)
          items = value.each_with_index.filter_map do |item, index|
            [@item.cast(item, "#{path}[#{index}]", wire:)]
          rescue InvalidParams
            raise unless wire && @skip_invalid
          end
          items.flatten(1).freeze
        end

        def fallback = [].freeze
      end

      # An object with free keys.
      class Dictionary
        def initialize(item) = @item = item

        def cast(value, path, wire: false)
          Types.fail!(path, "object", value) unless value.is_a?(Hash)
          value.to_h { |key, item| [key.to_s, @item.cast(item, "#{path}.#{key}", wire:)] }.freeze
        end

        def fallback = {}.freeze
      end

      # The first of several types that fits.
      class Choice
        def initialize(types) = @types = types

        def cast(value, path, wire: false)
          errors = @types.map do |type|
            return type.cast(value, path, wire:)
          rescue InvalidParams => e
            e
          end
          raise errors.last
        end

        def fallback = nil
      end

      # A named definition, looked up on first use so definitions may be recursive.
      class Reference
        def initialize(name, compiler)
          @name     = name
          @compiler = compiler
        end

        def cast(value, path, wire: false) = target.cast(value, path, wire:)
        def fallback = target.fallback

        private

        def target = @target ||= @compiler.type(@name)
      end
    end
  end
end

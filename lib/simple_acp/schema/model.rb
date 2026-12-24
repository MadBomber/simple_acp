# frozen_string_literal: true

module SimpleAcp
  module Schema
    # One property of a message.
    Field = Data.define(:name, :wire, :type, :required, :default, :lenient, :null_default, :const) do
      # Reads a value sent by the other side, applying the schema's leniency.
      def read(value, path)
        return default_value if value.nil? && null_default

        type.cast(value, path, wire: true)
      rescue InvalidParams
        raise unless lenient

        default_value
      end

      def default_value
        return type.cast(default, wire, wire: true) unless default.nil?

        type.fallback
      end
    end

    # A frozen protocol message. Subclasses are generated from the schema.
    #
    #   V1::TextContent.new(text: "hi").to_wire # => { "text" => "hi" }
    class Model
      class << self
        attr_reader :fields, :description

        # @param fields [Array<Field>]
        def define(fields, description: nil)
          Class.new(self) { setup(fields, description) }
        end

        # Reads JSON sent by the other side.
        def from_wire(hash) = cast(hash, label, wire: true)

        def cast(value, path = label, wire: false)
          return value if value.is_a?(self)

          Types.fail!(path, label, value) unless value.is_a?(Hash)
          wire ? read(value, path) : build(value, path)
        end

        def fallback = @fields.any?(&:required) ? nil : new

        def label = name.to_s.split("::").drop(2).join("::")

        def field(name) = @index[name]

        private

        def setup(fields, description)
          @description = description
          @fields      = fields.freeze
          @index       = fields.to_h { [it.name, it] }.freeze
          @wire_names  = fields.map(&:wire).freeze
          fields.each { |field| define_method(field.name) { value_of(field) } }
        end

        def build(hash, path)
          new(**hash.transform_keys(&:to_sym))
        rescue InvalidParams => e
          raise if path == label

          raise InvalidParams, "#{path}: #{e.message}"
        end

        def read(hash, path)
          values = {}
          @fields.each do |field|
            if hash.key?(field.wire)
              values[field.name] = field.read(hash[field.wire], "#{path}.#{field.wire}")
            elsif field.required
              raise InvalidParams, "#{path}: missing #{field.wire}"
            end
          end
          allocate.tap { it.send(:fill, values, hash.except(*@wire_names)) }
        end
      end

      # Fields the schema does not know, kept as they arrived.
      attr_reader :extra

      def initialize(**values)
        klass  = self.class
        values = defaults.merge(values)
        built  = values.to_h do |name, value|
          field = klass.field(name) or raise InvalidParams, "#{klass.label}: unknown field #{name}"
          [name, value.nil? && !field.required ? nil : field.type.cast(value, "#{klass.label}.#{name}")]
        end
        missing = klass.fields.select { it.required && !built.key?(it.name) }.map(&:name)
        raise InvalidParams, "#{klass.label}: missing #{missing.join(", ")}" if missing.any?

        fill(built, {})
      end

      # @return [Object, nil] a field by its Ruby name
      def [](name) = self.class.field(name.to_sym) && public_send(name)

      # Whether the field was given, even as nil.
      def given?(name) = @values.key?(name)

      # A copy with some fields replaced.
      def with(**changes) = self.class.new(**@values, **changes)

      # The given fields, nested messages included, with Ruby names.
      def to_h = @values.transform_values { plain(it) }

      def to_wire
        @values.to_h { |name, value| [self.class.field(name).wire, Types.dump(value)] }.merge(@extra)
      end

      def to_json(*) = JSON.generate(to_wire, *)

      def deconstruct_keys(_keys) = @values

      def ==(other) = other.instance_of?(self.class) && other.to_wire == to_wire
      alias eql? ==

      def hash = [self.class, to_wire].hash

      def inspect
        "#<#{self.class.label}#{@values.map { |name, value| " #{name}=#{value.inspect}" }.join}>"
      end
      alias to_s inspect

      private

      # Required fields a Ruby caller may leave out: a union's tag, and lists
      # the schema lets the other side send as null.
      def defaults
        self.class.fields.select { it.const || (it.required && it.null_default) }
            .to_h { [it.name, it.const || it.default_value] }
      end

      def fill(values, extra)
        @values = values.freeze
        @extra  = extra.freeze
        freeze
      end

      def value_of(field)
        @values.fetch(field.name) { field.default_value }
      end

      def plain(value)
        case value
        when Model then value.to_h
        when Array then value.map { plain(it) }
        else value
        end
      end
    end
  end
end

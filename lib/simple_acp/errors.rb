# frozen_string_literal: true

module SimpleAcp
  # Base of every error the library raises.
  class Error < StandardError; end

  # An error with a JSON-RPC code. Raise one in a handler to choose what the
  # other side sees; a request the other side rejects raises one here.
  class ProtocolError < Error
    class << self
      def code(value = nil)
        return @code = value if value

        @code || (superclass.respond_to?(:code) ? superclass.code : -32_603)
      end

      # Builds the matching subclass from a JSON-RPC error object.
      def from_wire(error)
        error = {} unless error.is_a?(Hash)
        klass = CODES.fetch(error["code"], ProtocolError)
        klass.new(error["message"] || "Unknown error", code: error["code"], data: error["data"])
      end
    end

    attr_reader :code, :data

    def initialize(message = nil, code: nil, data: nil)
      @code = code || self.class.code
      @data = data
      super(message)
    end

    # The message plus any detail the other side sent, so the real reason of a
    # rejected request is never lost.
    def detailed_message(highlight: false, **)
      base = super
      detail = data_text
      detail.nil? || message.include?(detail) ? base : "#{base}: #{detail}"
    end

    def to_wire
      { "code" => code, "message" => message, "data" => data }.compact
    end

    private

    def data_text
      case data
      when nil then nil
      when String then data
      when Hash then data["details"] || data["message"] || JSON.generate(data)
      else JSON.generate(data)
      end
    end
  end

  class ParseError       < ProtocolError; code(-32_700); end
  class InvalidRequest   < ProtocolError; code(-32_600); end
  class MethodNotFound   < ProtocolError; code(-32_601); end
  class InvalidParams    < ProtocolError; code(-32_602); end
  class InternalError    < ProtocolError; code(-32_603); end
  class AuthRequired     < ProtocolError; code(-32_000); end
  class ResourceNotFound < ProtocolError; code(-32_002); end

  # The work was cancelled, by either side.
  class Cancelled < ProtocolError
    code(-32_800)

    def initialize(message = "Request cancelled", **) = super
  end

  class ProtocolError
    CODES = [ParseError, InvalidRequest, MethodNotFound, InvalidParams, InternalError,
             AuthRequired, ResourceNotFound, Cancelled].to_h { [it.code, it] }.freeze
  end

  # The other side lacks the capability this call needs.
  class Unsupported < Error; end

  # The agent program could not be started.
  class LaunchError < Error; end

  # The other side went away.
  class ConnectionClosed < Error; end

  # No answer arrived in time.
  class TimeoutError < Error; end
end

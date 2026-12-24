# frozen_string_literal: true

module SimpleAcp
  module Schema
    # Converts between wire names (sessionId) and Ruby names (session_id, SessionId).
    module Names
      module_function

      def snake(name)
        name.delete_prefix("_").gsub(/([a-z\d])([A-Z])/, '\1_\2').tr("-", "_").downcase.to_sym
      end

      def constant(name)
        name.split(/[^A-Za-z\d]+/).reject(&:empty?).map { it[0].upcase + it[1..] }.join
      end
    end
  end
end

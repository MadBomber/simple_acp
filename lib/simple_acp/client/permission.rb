# frozen_string_literal: true

module SimpleAcp
  class Client
    # Turns a policy's decision into the answer to a permission request.
    class Permission
      KINDS = { allow: %w[allow_once allow_always], allow_always: %w[allow_always allow_once],
                reject: %w[reject_once reject_always], reject_always: %w[reject_always reject_once] }.freeze

      def initialize(policy)
        raise ArgumentError, "unknown permission policy: #{policy.inspect}" unless
          policy.respond_to?(:call) || KINDS.key?(policy)

        @policy = policy
      end

      # @return [V1::RequestPermissionResponse]
      def answer(request)
        decision = @policy.respond_to?(:call) ? @policy.call(request) : @policy
        option   = option_id(decision, request.options)
        outcome  = option ? { outcome: :selected, option_id: option } : { outcome: :cancelled }
        V1::RequestPermissionResponse.new(outcome:)
      end

      # @return [String, nil] nil when no option fits, which cancels the request
      def option_id(decision, options)
        case decision
        when V1::PermissionOption then decision.option_id
        when String then options.find { it.option_id == decision }&.option_id
        else
          wanted = KINDS.fetch(decision == true ? :allow : decision || :reject)
          wanted.filter_map { |kind| options.find { it.kind == kind }&.option_id }.first
        end
      end
    end
  end
end

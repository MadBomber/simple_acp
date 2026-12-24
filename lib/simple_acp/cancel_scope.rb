# frozen_string_literal: true

module SimpleAcp
  # Work that can be cancelled once, from any thread. Callbacks added after the
  # cancellation run at once.
  class CancelScope
    def initialize
      @lock      = Mutex.new
      @cancelled = false
      @callbacks = {}.compare_by_identity
    end

    def cancelled? = @cancelled

    # Runs the block on cancellation.
    # @return [Object] a key for {#off_cancel}
    def on_cancel(&callback)
      run_now = @lock.synchronize do
        @callbacks[callback] = true unless @cancelled
        @cancelled
      end
      callback.call if run_now
      callback
    end

    def off_cancel(callback) = @lock.synchronize { @callbacks.delete(callback) }

    def cancel
      callbacks = @lock.synchronize do
        return if @cancelled

        @cancelled = true
        @callbacks.keys.tap { @callbacks.clear }
      end
      callbacks.each(&:call)
    end

    # Raises Cancelled if the work was cancelled.
    def check! = (raise Cancelled if cancelled?)
  end
end

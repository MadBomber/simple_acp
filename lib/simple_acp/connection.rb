# frozen_string_literal: true

module SimpleAcp
  # JSON-RPC 2.0 in both directions over a transport.
  #
  # The handler answers two messages:
  # - `receive_request(call)` runs on the reader thread, in arrival order, and
  #   returns a callable that does the work on a thread of its own.
  # - `receive_notification(method, params)` runs in arrival order.
  #
  # A response reaches its caller only after every notification that arrived
  # before it was handled, so a finished prompt has all its updates.
  class Connection
    # A request from the other side. It is answered at most once.
    class Call
      attr_reader :id, :method, :params, :scope

      def initialize(id, method, params, &respond)
        @id      = id
        @method  = method
        @params  = params
        @scope   = CancelScope.new
        @respond = respond
        @lock    = Mutex.new
      end

      # Runs the block once the result is sent. An error skips it.
      def after_result(&block) = @after = block

      def respond(result)
        answer("result" => result)
        @after&.call
      end

      def fail(error) = answer("error" => error.to_wire)

      private

      def answer(body)
        respond = @lock.synchronize { @respond.tap { @respond = nil } }
        respond&.call(body)
      end
    end

    # A response, and how many notifications arrived before it.
    Reply = Data.define(:frame, :position)

    # @param on_error [#call] receives (exception, where) for errors in handlers
    def initialize(transport, handler, on_error: nil)
      @transport = transport
      @handler   = handler
      @on_error  = on_error || ->(error, where) { $stderr.puts "simple_acp: #{where}: #{error.full_message}" }
      @lock      = Mutex.new
      @handled   = ConditionVariable.new
      @last_id   = 0
      @pending   = {}
      @calls     = {}
      @workers   = []
      @received  = 0
      @processed = 0
      @inbox     = Thread::Queue.new
      @closed    = false
    end

    def start
      @dispatcher = thread { dispatch_notifications }
      @reader     = thread { read_messages }
      self
    end

    def closed? = @closed

    # Sends a request and waits for its result.
    #
    # @param scope [CancelScope, nil] cancels the request with it
    # @param timeout [Numeric, nil] seconds to wait before cancelling it
    # @yield once the request is sent, before waiting
    def request(method, params = {}, scope: nil, timeout: nil)
      scope&.check!
      id, queue = open_request
      callback  = scope&.on_cancel { abandon(id, Cancelled.new) }
      send_message("id" => id, "method" => method, "params" => params)
      yield if block_given?
      reply = queue.pop(timeout:)
      reply ||= abandon(id, TimeoutError.new("No answer to #{method} within #{timeout} seconds")) && queue.pop
      result_of(reply)
    ensure
      scope.off_cancel(callback) if callback
      @lock.synchronize { @pending.delete(id) }
    end

    def notify(method, params = {}) = send_message("method" => method, "params" => params)

    # Waits until the other side closes the connection.
    def wait = @reader&.join

    # Waits for running handlers, up to a number of seconds in all.
    def drain(seconds)
      deadline = now + seconds
      workers  = @lock.synchronize { @workers.dup }
      workers.each { it.join([deadline - now, 0].max) unless it == Thread.current }
    end

    def close(reason = "The connection is closed")
      pending, calls = @lock.synchronize do
        return if @closed

        @closed = true
        [@pending.values, @calls.values]
      end
      pending.each { it.push(ConnectionClosed.new(reason)) }
      calls.each { it.scope.cancel }
      @inbox.close
      @transport.close
    end

    private

    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def thread(&) = Thread.new(&).tap { it.report_on_exception = false }

    # --- sending -------------------------------------------------------------

    def open_request
      @lock.synchronize do
        raise ConnectionClosed, "The connection is closed" if @closed

        queue = Thread::Queue.new
        @pending[@last_id += 1] = queue
        [@last_id, queue]
      end
    end

    def send_message(message)
      @transport.write(JSON.generate({ "jsonrpc" => "2.0", **message }))
    end

    # Gives up on a request: tells the other side, and wakes the caller.
    def abandon(id, error)
      queue = @lock.synchronize { @pending.delete(id) } or return true
      queue.push(error)
      notify("$/cancel_request", { "requestId" => id })
      true
    rescue ConnectionClosed
      true
    end

    def result_of(reply)
      raise reply if reply.is_a?(Exception)

      wait_for_notifications(reply.position)
      raise ProtocolError.from_wire(reply.frame["error"]) if reply.frame["error"]

      reply.frame["result"]
    end

    def wait_for_notifications(position)
      return if Thread.current == @dispatcher # it would wait for itself

      @lock.synchronize { @handled.wait(@lock) until @processed >= position || !@dispatcher.alive? }
    end

    # --- receiving -----------------------------------------------------------

    def read_messages
      while (line = @transport.read)
        receive(line)
      end
    rescue ConnectionClosed
      nil
    ensure
      close("The other side closed the connection")
    end

    def receive(line)
      frame = JSON.parse(line)
      return reject(InvalidRequest.new("Expected a JSON-RPC object")) unless frame.is_a?(Hash)

      if !frame.key?("method") then receive_response(frame)
      elsif frame.key?("id") then receive_request(frame)
      else receive_notification(frame)
      end
    rescue JSON::ParserError, EncodingError
      reject(ParseError.new("Invalid JSON"))
    end

    def reject(error) = send_message("id" => nil, "error" => error.to_wire)

    def receive_response(frame)
      @lock.synchronize { @pending.delete(frame["id"])&.push(Reply.new(frame, @received)) }
    end

    def receive_notification(frame)
      method = frame["method"]
      params = frame["params"] || {}
      return cancel_call(params["requestId"]) if method == "$/cancel_request"

      @lock.synchronize { @received += 1 }
      @inbox.push([method, params])
    rescue ClosedQueueError
      nil
    end

    def cancel_call(id) = @lock.synchronize { @calls[id] }&.scope&.cancel

    def receive_request(frame)
      id   = frame["id"]
      call = Call.new(id, frame["method"], frame["params"] || {}) do |body|
        @lock.synchronize { @calls.delete(id) }
        send_message("id" => id, **body)
      end
      @lock.synchronize { @calls[id] = call }
      work = guard(call) { @handler.receive_request(call) }
      perform(call, work) if work.respond_to?(:call)
    end

    def perform(call, work)
      worker = thread { guard(call) { call.respond(work.call) } }
      @lock.synchronize do
        @workers.select!(&:alive?)
        @workers << worker
      end
    end

    # Turns an exception into an error response. Only a ProtocolError's message
    # is sent, so an unexpected failure cannot leak paths or secrets.
    def guard(call)
      yield
    rescue ConnectionClosed
      nil
    rescue ProtocolError => e
      answer_error(call, e)
    rescue StandardError, NotImplementedError => e
      report(e, call.method)
      answer_error(call, InternalError.new("Internal error"))
    end

    def answer_error(call, error)
      call.fail(error)
      nil
    rescue ConnectionClosed
      nil
    end

    def dispatch_notifications
      while (method, params = @inbox.pop)
        begin
          @handler.receive_notification(method, params)
        rescue ConnectionClosed
          nil
        rescue StandardError => e
          report(e, method)
        end
        @lock.synchronize do
          @processed += 1
          @handled.broadcast
        end
      end
    ensure
      @lock.synchronize { @handled.broadcast }
    end

    def report(error, where) = @on_error.call(error, where)
  end
end

# frozen_string_literal: true

module SimpleAcp
  # Runs an agent's commands on this machine.
  class Terminals
    # A running or finished command with the end of its output.
    class Terminal
      attr_reader :truncated

      def initialize(command, args, env:, cwd:, limit: nil)
        @limit     = limit
        @output    = "".b
        @truncated = false
        @lock      = Mutex.new
        reader, writer = IO.pipe
        pid = Process.spawn(env, [command, command], *args, chdir: cwd, in: File::NULL,
                            out: writer, err: writer, pgroup: true)
        @waiter    = Process.detach(pid)
        @collector = Thread.new { collect(reader) }
      ensure
        writer&.close
      end

      # The output so far, cut at a character boundary.
      def output
        @lock.synchronize { @output.dup }.force_encoding(Encoding::UTF_8).then do |text|
          text = text.byteslice(1..) while @truncated && !text.empty? && !text[0].valid_encoding?
          text.scrub
        end
      end

      def exit_status
        return if @waiter.alive?

        status = @waiter.value
        { exit_code: status.exitstatus, signal: status.termsig && Signal.signame(status.termsig) }.compact
      end

      def wait
        @waiter.join
        @collector.join(1)
        exit_status
      end

      def kill = ProcessGroup.stop(@waiter)

      private

      def collect(reader)
        loop { append(reader.readpartial(65_536)) }
      rescue IOError
        reader.close
      end

      def append(data)
        @lock.synchronize do
          @output << data
          next unless @limit && @output.bytesize > @limit

          @output    = @output.byteslice(-@limit, @limit) || "".b
          @truncated = true
        end
      end
    end

    # @param approve [#call, nil] receives the CreateTerminalRequest and decides
    #   whether the command may run; without it every command may
    def initialize(&approve)
      @approve   = approve
      @terminals = {}
      @lock      = Mutex.new
    end

    def create_terminal(request, session)
      raise InvalidRequest, "The command was not allowed" if @approve && !@approve.call(request)

      cwd = request.cwd || session.cwd
      env = request.env.to_h { [it.name, it.value] }
      terminal = Terminal.new(request.command, request.args, env:, cwd:, limit: request.output_byte_limit)
      id = "term_#{SecureRandom.hex(6)}"
      @lock.synchronize { @terminals[id] = terminal }
      { terminal_id: id }
    rescue SystemCallError => e
      raise InvalidRequest, "Cannot run #{request.command}: #{e.message}"
    end

    def terminal_output(request, _session)
      terminal = find(request)
      status   = terminal.exit_status
      output   = terminal.output
      { output:, truncated: terminal.truncated, exit_status: status }.compact
    end

    def wait_for_terminal_exit(request, _session) = find(request).wait

    def kill_terminal(request, _session)
      find(request).kill
      {}
    end

    def release_terminal(request, _session)
      terminal = find(request)
      @lock.synchronize { @terminals.delete(request.terminal_id) }
      terminal.kill
      {}
    end

    # Stops everything still running.
    def close
      @lock.synchronize { @terminals.values.tap { @terminals.clear } }.each(&:kill)
    end

    private

    def find(request)
      @lock.synchronize { @terminals[request.terminal_id] } or
        raise ResourceNotFound, "No such terminal: #{request.terminal_id}"
    end
  end
end

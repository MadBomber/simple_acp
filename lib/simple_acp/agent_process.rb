# frozen_string_literal: true

module SimpleAcp
  # Stops a child process and everything it started.
  module ProcessGroup
    module_function

    # Sends TERM, then KILL if the process is still there after the grace time.
    def stop(waiter, grace: 2)
      return if waiter.join(0)

      signal("TERM", waiter.pid)
      signal("KILL", waiter.pid) unless waiter.join(grace)
      waiter.join(grace)
    end

    def signal(name, pid)
      Process.kill(name, -pid)
    rescue Errno::ESRCH
      nil
    rescue Errno::EPERM # macOS says this when part of the group is already gone
      begin
        Process.kill(name, pid)
      rescue SystemCallError
        nil
      end
    end
  end

  # An agent program run as a child process, used as a transport.
  class AgentProcess
    STDERR_KEPT = 4_000

    # @param stderr [IO, #call, nil] where the agent's stderr lines also go.
    #   The last part is always kept, to explain an agent that dies.
    def initialize(*command, env: {}, chdir: nil, stderr: nil)
      raise ArgumentError, "no agent command given" if command.empty?

      @name   = command.first
      @stderr = stderr
      @kept   = +""
      spawn(command, env.to_h { |name, value| [name.to_s, value&.to_s] }, chdir)
    end

    def pid = @waiter.pid

    def alive? = @waiter.alive?

    def read = @transport.read

    def write(message)
      @transport.write(message)
    end

    # Closes the agent's stdin, which asks it to finish, then stops it.
    def close(grace: 1)
      @input.close unless @input.closed?
      @waiter.join(grace)
      ProcessGroup.stop(@waiter)
      @collector.join(1)
      @transport.close
    end

    # The end of what the agent wrote to stderr.
    def stderr_tail = @kept.dup.scrub

    # Why the agent is gone, or nil while it runs.
    def obituary
      @waiter.join(1) or return
      @collector.join(1)
      status = @waiter.value
      reason = status.signaled? ? "was killed by signal #{status.termsig}" : "exited with status #{status.exitstatus}"
      "#{@name} #{reason}#{": #{stderr_tail.strip}" unless stderr_tail.strip.empty?}"
    end

    private

    def spawn(command, env, chdir)
      child_in, @input = IO.pipe
      output, child_out = IO.pipe
      errors, child_err = IO.pipe
      options = { in: child_in, out: child_out, err: child_err, pgroup: true, chdir: }.compact
      # The [name, name] form never goes through a shell.
      pid = Process.spawn(env, [command.first, command.first], *command.drop(1), **options)
      @waiter    = Process.detach(pid)
      @transport = Transport.new(output, @input)
      @collector = Thread.new { collect(errors) }
    rescue SystemCallError => e
      [@input, output, errors].compact.each(&:close)
      raise LaunchError, "Cannot start #{command.first}: #{e.message}"
    ensure
      [child_in, child_out, child_err].compact.each(&:close)
    end

    def collect(errors)
      errors.each_line do |line|
        @kept = (@kept + line).then { it.length > STDERR_KEPT ? it[-STDERR_KEPT..] : it }
        @stderr.respond_to?(:call) ? @stderr.call(line) : @stderr&.write(line)
      end
    rescue IOError
      nil
    end
  end
end

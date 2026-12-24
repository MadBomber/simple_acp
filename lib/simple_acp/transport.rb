# frozen_string_literal: true

module SimpleAcp
  # Carries newline-delimited JSON over a pair of IOs. To use another medium,
  # pass any object with the same `read`, `write` and `close`.
  class Transport
    # Takes over the process's own stdin and stdout, for an agent program.
    # Afterwards STDOUT points at stderr, so neither a `puts` nor a program the
    # agent starts can write into the protocol.
    def self.stdio
      input  = $stdin.dup
      output = $stdout.dup
      $stdin.reopen(File::NULL)
      $stdout.reopen($stderr)
      new(input, output)
    end

    # Two transports joined to each other, for tests.
    def self.pair
      left_in, right_out = IO.pipe
      right_in, left_out = IO.pipe
      [new(left_in, left_out), new(right_in, right_out)]
    end

    def initialize(input, output)
      @input  = input.tap { it.set_encoding(Encoding::UTF_8) }
      @output = output.tap { it.sync = true }
      @lock   = Mutex.new
    end

    # @return [String, nil] the next message, or nil at the end
    def read
      loop do
        line = @input.gets("\n", chomp: true) or return
        return line if line.b.match?(/\S/) # bytes, as it may not be valid UTF-8
      end
    rescue IOError, SystemCallError
      nil
    end

    def write(message)
      @lock.synchronize { @output.write(message, "\n") }
    rescue IOError, SystemCallError => e
      raise ConnectionClosed, "The connection is closed (#{e.message})"
    end

    def close
      [@output, @input].each do |io|
        io.close unless io.closed?
      rescue IOError, SystemCallError
        nil
      end
    end
  end
end

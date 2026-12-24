# frozen_string_literal: true

require "fileutils"

module SimpleAcp
  # Serves an agent's file requests from disk, inside the session's
  # directories only.
  class Files
    # Paths an agent may not write, because they decide what gets run or approved.
    PROTECTED = %w[.git .hg .svn .claude .codex .cursor .idea .vscode .zed .envrc .mcp.json].freeze

    # @param roots [Array<String>] allowed directories; the session's own if empty
    # @param write [Boolean] whether the agent may change files
    # @param protect [Array<String>] file and directory names closed to writing
    def initialize(*roots, write: true, protect: PROTECTED)
      @roots   = roots
      @write   = write
      @protect = protect.map(&:downcase)
    end

    def capabilities = { read_text_file: true, write_text_file: @write }

    def read_text_file(request, session)
      text = File.read(resolve(request.path, session), encoding: "UTF-8")
      raise InvalidParams, "Not a UTF-8 text file: #{request.path}" unless text.valid_encoding?

      { content: slice(text, request.line, request.limit) }
    rescue Errno::ENOENT
      raise ResourceNotFound, "File not found: #{request.path}"
    rescue SystemCallError => e
      raise InvalidRequest, e.message
    end

    def write_text_file(request, session)
      raise InvalidRequest, "Writing files is not allowed" unless @write

      path = resolve(request.path, session)
      raise InvalidRequest, "This path is protected: #{request.path}" if protected?(path)

      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, request.content)
      {}
    rescue SystemCallError => e
      raise InvalidRequest, e.message
    end

    # The real path, with symbolic links followed, if it is inside a root.
    def resolve(path, session)
      raise InvalidParams, "Not an absolute path: #{path}" unless File.absolute_path?(path)

      real  = real_path(path)
      roots = @roots.empty? ? session.roots : @roots
      return real if roots.any? { inside?(real, File.realpath(it)) }

      raise InvalidRequest, "Outside the session's directories: #{path}"
    end

    private

    def inside?(path, root) = path == root || path.start_with?("#{root.chomp("/")}/")

    # File.realpath for a path whose last parts may not exist yet.
    def real_path(path)
      File.realpath(path)
    rescue Errno::ENOENT
      raise InvalidRequest, "A broken symbolic link: #{path}" if File.symlink?(path)

      parent = File.dirname(File.expand_path(path))
      File.join(real_path(parent), File.basename(path))
    end

    def protected?(path) = path.downcase.split("/").intersect?(@protect)

    def slice(text, line, limit)
      return text unless line || limit

      text.lines.drop([(line || 1) - 1, 0].max).then { limit ? it.first(limit) : it }.join
    end
  end
end

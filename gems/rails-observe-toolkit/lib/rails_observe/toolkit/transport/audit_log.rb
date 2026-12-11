module RailsObserve
  module Toolkit
    module Transport
      # One JSON line per backend call: what was asked, how it ended and what it cost. Headers
      # (credentials) are never recorded.
      class AuditLog
        def self.null
          new(nil)
        end

        # Takes an IO, or a file path that is appended to.
        def self.to_file(path)
          FileUtils.mkdir_p(File.dirname(path))
          new(File.open(path, "a").tap { |io| io.sync = true })
        end

        def initialize(io)
          @io = io
          @mutex = Mutex.new
        end

        def record(entry)
          return unless @io

          line = JSON.generate({ timestamp: Time.now.utc.iso8601(3) }.merge(entry))
          @mutex.synchronize { @io.write("#{line}\n") }
        end
      end
    end
  end
end

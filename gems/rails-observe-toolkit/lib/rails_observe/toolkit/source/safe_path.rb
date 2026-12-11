module RailsObserve
  module Toolkit
    module Source
      # The source reader could not give what was asked: no such file, outside the checkout, git missing...
      # The message says why, and callers turn it into a note in the report instead of failing.
      class Unavailable < Toolkit::Error; end

      # File names come from telemetry, which is untrusted: a crafted span could name `../../config/master.key`.
      # Only paths that look like source files inside the checkout pass; everything else is refused before any
      # file is opened or any git command is run.
      module SafePath
        SOURCE_EXTENSIONS = %w[.rb .erb .haml .slim .rake .ru .builder .jbuilder .js .mjs .ts].freeze
        MAX_LENGTH = 300

        # Returns the path if it is acceptable; raises Unavailable otherwise.
        def self.check!(path)
          raise Unavailable, "the file name is not usable" unless usable_string?(path)
          raise Unavailable, "#{path.inspect} is not a relative path inside the app" if path.start_with?("/", "-") || path.include?("\\")

          segments = path.split("/", -1)
          raise Unavailable, "#{path.inspect} has an empty, hidden or parent segment" if segments.any? { |segment| segment.empty? || segment.start_with?(".") }
          raise Unavailable, "#{path.inspect} is not a source file" unless SOURCE_EXTENSIONS.include?(File.extname(path))

          path
        end

        def self.usable_string?(path)
          path.is_a?(String) && !path.empty? && path.length <= MAX_LENGTH && !path.include?("\0")
        end
        private_class_method :usable_string?
      end
    end
  end
end

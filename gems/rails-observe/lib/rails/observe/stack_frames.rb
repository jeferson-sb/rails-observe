module Rails
  module Observe
    # Splits an exception's backtrace into app code, gem code and Ruby itself, with app paths made
    # relative to the app root. The toolkit uses the app frames to read the matching source at the
    # deployed release; gem frames carry the gem name and version.
    class StackFrames
      Frame = Data.define(:kind, :path, :line, :label, :package) do
        def app? = kind == :app
      end

      GEM_FRAME = %r{/gems/(?<package>[^/]+?-\d[^/]*)/(?<path>.+)\z}
      BACKTRACE_LINE = /\A(?<path>.+?):(?<line>\d+)(?::in [`'](?<label>.*)')?\z/

      def initialize(root:)
        @root = "#{root.to_s.chomp('/')}/"
      end

      def classify(exception)
        locations(exception).map { |path, line, label| frame(path, line, label) }
      end

      private
        def locations(exception)
          from_locations = exception.backtrace_locations
          return from_locations.map { |location| [ location.absolute_path || location.path, location.lineno, location.label ] } if from_locations

          Array(exception.backtrace).filter_map do |entry|
            match = BACKTRACE_LINE.match(entry)
            [ match[:path], match[:line].to_i, match[:label] ] if match
          end
        end

        def frame(path, line, label)
          gem_match = GEM_FRAME.match(path)
          return Frame.new(kind: :gem, path: gem_match[:path], line: line, label: label, package: gem_match[:package]) if gem_match
          return Frame.new(kind: :app, path: path.delete_prefix(@root), line: line, label: label, package: nil) if path.start_with?(@root)

          Frame.new(kind: :ruby, path: path, line: line, label: label, package: nil)
        end
    end
  end
end

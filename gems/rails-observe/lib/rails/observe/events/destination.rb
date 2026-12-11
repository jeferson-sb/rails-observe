module Rails
  module Observe
    module Events
      # Resolves config.rails_observe.event_destination to an IO that is flushed on every write,
      # so a crash does not lose the last events.
      module Destination
        def self.open(config)
          case config.event_destination
          in nil then nil
          in :stdout then $stdout.tap { |io| io.sync = true }
          in String | Pathname => path then open_file(Pathname(config.source_root).join(path))
          else raise ArgumentError, "rails_observe.event_destination must be nil, :stdout or a file path"
          end
        end

        def self.open_file(path)
          path.dirname.mkpath
          File.open(path, "a").tap { |io| io.sync = true }
        end
        private_class_method :open_file
      end
    end
  end
end

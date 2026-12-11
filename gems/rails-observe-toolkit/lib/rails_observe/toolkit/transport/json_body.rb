module RailsObserve
  module Toolkit
    module Transport
      module JsonBody
        def self.parse(response)
          JSON.parse(response.body)
        rescue JSON::ParserError
          raise InvalidResponse, "expected JSON from the backend, got #{response.body[0, 100].inspect}"
        end
      end
    end
  end
end

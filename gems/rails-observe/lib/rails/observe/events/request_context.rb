module Rails
  module Observe
    module Events
      # Puts request metadata on every event emitted while handling the request, including
      # Rails' own action_controller.request_started. Rails clears the context when the
      # request finishes. Must run after ActionDispatch::RequestId.
      class RequestContext
        def initialize(app)
          @app = app
        end

        def call(env)
          request = ActionDispatch::Request.new(env)
          Rails.event.set_context(
            request_id: request.request_id,
            http_method: request.request_method,
            path: request.path # without the query string, which can carry unfiltered secrets
          )
          @app.call(env)
        end
      end
    end
  end
end

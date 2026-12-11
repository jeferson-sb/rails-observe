module RailsObserve
  module Toolkit
    module Transport
      # The one way the toolkit talks to a backend. It can only GET, only endpoints on its allowlist,
      # within its limits, and every call is counted against the budget and written to the audit log.
      # There is deliberately no method for any other verb.
      class ReadOnlyClient
        Response = Data.define(:status, :body, :duration_ms)

        RETRYABLE_STATUSES = [ 502, 503, 504 ].freeze
        CONNECTION_ERRORS = [
          SocketError, EOFError, OpenSSL::SSL::SSLError, Net::ProtocolError, Net::HTTPBadResponse,
          Errno::ECONNREFUSED, Errno::ECONNRESET, Errno::ECONNABORTED, Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::EPIPE
        ].freeze
        TIMEOUT_ERRORS = [ Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout ].freeze

        attr_reader :limits

        # headers: sent on every request (for credentials or a tenant id); they are never logged.
        def initialize(base_url:, backend:, allowlist:, headers: {}, limits: Limits.default, audit_log: AuditLog.null, budget: CallBudget.unlimited)
          @base_uri = parse_base_url(base_url)
          @backend = backend
          @allowlist = allowlist
          @headers = headers
          @limits = limits
          @audit_log = audit_log
          @budget = budget
        end

        def get(path, params = {})
          @allowlist.check!("GET", path)
          @budget.consume!(@backend)
          perform(path, params.compact)
        end

        private
          def perform(path, params)
            started = clock
            attempts = 0
            begin
              attempts += 1
              response = fetch(path, params)
              record(path, params, started, attempts, status: response.status, bytes: response.body.bytesize)
              response
            rescue Error => error
              if retryable?(error) && attempts <= @limits.retries
                sleep(@limits.retry_delay)
                retry
              end
              record(path, params, started, attempts, status: (error.status if error.respond_to?(:status)), error: error)
              raise
            end
          end

          def fetch(path, params)
            uri = build_uri(path, params)
            started = clock
            status = body = nil

            http_connection(uri).start do |http|
              http.request(build_request(uri)) do |http_response|
                refuse_oversized(http_response)
                status = http_response.code.to_i
                body = read_capped(http_response)
              end
            end

            response = Response.new(status: status, body: body, duration_ms: ((clock - started) * 1000).round(1))
            raise_for_status(response)
            response
          rescue *TIMEOUT_ERRORS => error
            raise RequestTimeout, "#{@backend} did not answer in time (#{error.class})"
          rescue *CONNECTION_ERRORS => error
            raise ConnectionFailed, "could not reach #{@backend}: #{error.class}: #{error.message}"
          end

          # Net::HTTP quietly retries idempotent requests (including after a timeout), which would hit
          # a struggling backend twice and hide it from the budget and audit log. Retrying is ours to decide.
          def http_connection(uri)
            Net::HTTP.new(uri.host, uri.port).tap do |http|
              http.use_ssl = uri.scheme == "https"
              http.open_timeout = @limits.open_timeout
              http.read_timeout = @limits.read_timeout
              http.max_retries = 0
            end
          end

          def build_request(uri)
            Net::HTTP::Get.new(uri).tap do |request|
              request["Accept"] = "application/json"
              request["User-Agent"] = "rails-observe-toolkit/#{VERSION}"
              @headers.each { |name, value| request[name] = value }
            end
          end

          def build_uri(path, params)
            @base_uri.dup.tap do |uri|
              uri.path = "#{@base_uri.path.chomp('/')}#{path}"
              uri.query = URI.encode_www_form(params) unless params.empty?
            end
          end

          def refuse_oversized(http_response)
            declared = http_response["content-length"]&.to_i
            return unless declared && declared > @limits.max_response_bytes

            raise ResponseTooLarge, "#{@backend} announced #{declared} bytes; the limit is #{@limits.max_response_bytes}"
          end

          # Reads the body in chunks and stops as soon as it passes the limit, so a runaway response
          # is never held in memory.
          def read_capped(http_response)
            body = +""
            http_response.read_body do |chunk|
              body << chunk
              raise ResponseTooLarge, "#{@backend} sent more than #{@limits.max_response_bytes} bytes" if body.bytesize > @limits.max_response_bytes
            end
            body.force_encoding(Encoding::UTF_8).scrub
          end

          # Redirects are errors, not followed: a backend must not be able to send us elsewhere.
          def raise_for_status(response)
            return if response.status < 300
            raise NotFound.new(status: response.status, body: response.body) if response.status == 404

            raise HttpError.new(status: response.status, body: response.body)
          end

          def retryable?(error)
            error.is_a?(ConnectionFailed) || (error.is_a?(HttpError) && RETRYABLE_STATUSES.include?(error.status))
          end

          def record(path, params, started, attempts, status: nil, bytes: nil, error: nil)
            @audit_log.record(
              backend: @backend,
              method: "GET",
              path: path,
              params: params,
              status: status,
              bytes: bytes,
              attempts: attempts,
              duration_ms: ((clock - started) * 1000).round(1),
              error: error && "#{error.class.name.split('::').last}: #{error.message[0, 200]}"
            )
          end

          def parse_base_url(url)
            uri = URI.parse(url.to_s)
            raise ArgumentError, "base_url must be an http or https URL, got #{url.inspect}" unless uri.is_a?(URI::HTTP) && !uri.host.to_s.empty?
            raise ArgumentError, "put credentials in headers, not in the URL" if uri.userinfo

            uri
          rescue URI::InvalidURIError
            raise ArgumentError, "base_url must be an http or https URL, got #{url.inspect}"
          end

          def clock
            Process.clock_gettime(Process::CLOCK_MONOTONIC)
          end
      end
    end
  end
end

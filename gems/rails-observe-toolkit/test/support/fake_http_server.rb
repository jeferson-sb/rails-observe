require "socket"

# A tiny real HTTP server on localhost, so transport tests exercise Net::HTTP for real (timeouts,
# streaming, refused connections) without a mocking library.
#
# The handler gets a Request and returns [status, headers, body]. A body that is a Proc is called
# with the socket after the headers, to stream raw bytes with no Content-Length.
class FakeHttpServer
  Request = Data.define(:verb, :target, :headers, :body) do
    def json
      JSON.parse(body)
    end

    def path
      target.split("?", 2).first
    end

    def query
      URI.decode_www_form(target.split("?", 2)[1].to_s).to_h { |key, value| [ key, value ] }
    end

    def query_pairs
      URI.decode_www_form(target.split("?", 2)[1].to_s)
    end
  end

  REASONS = { 200 => "OK", 400 => "Bad Request", 401 => "Unauthorized", 429 => "Too Many Requests", 404 => "Not Found", 302 => "Found", 500 => "Internal Server Error", 503 => "Service Unavailable" }.freeze

  attr_reader :requests

  def initialize(&handler)
    @handler = handler || ->(_request) { [ 200, {}, "{}" ] }
    @requests = []
    @server = TCPServer.new("127.0.0.1", 0)
    @thread = Thread.new { serve }
    @thread.report_on_exception = false
  end

  def url
    "http://127.0.0.1:#{@server.addr[1]}"
  end

  def stop
    @server.close unless @server.closed?
    @thread.join(1)
  end

  private
    def serve
      loop do
        socket = @server.accept
        Thread.new(socket) { |client| handle(client) }.report_on_exception = false
      end
    rescue IOError, Errno::EBADF
      nil
    end

    def handle(socket)
      request = read_request(socket)
      @requests << request
      status, headers, body = @handler.call(request)
      write_response(socket, status, headers, body)
    rescue Errno::EPIPE, Errno::ECONNRESET, IOError
      nil
    ensure
      socket.close unless socket.closed?
    end

    def read_request(socket)
      verb, target, = socket.gets.to_s.split(" ")
      headers = {}
      while (line = socket.gets) && line != "\r\n"
        name, value = line.split(":", 2)
        headers[name.downcase] = value.to_s.strip
      end
      Request.new(verb: verb, target: target, headers: headers, body: socket.read(headers["content-length"].to_i).to_s)
    end

    def write_response(socket, status, headers, body)
      socket.write("HTTP/1.1 #{status} #{REASONS.fetch(status, 'Status')}\r\n")
      headers.each { |name, value| socket.write("#{name}: #{value}\r\n") }
      if body.respond_to?(:call)
        socket.write("Connection: close\r\n\r\n")
        body.call(socket)
      else
        socket.write("Content-Length: #{body.bytesize}\r\n") unless headers.keys.any? { |name| name.casecmp?("content-length") }
        socket.write("Connection: close\r\n\r\n#{body}")
      end
    end
end

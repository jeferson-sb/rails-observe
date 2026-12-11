require "minitest/autorun"

# The eval harness is dev tooling that lives beside the gem, not in it.
$LOAD_PATH.unshift(File.expand_path("../evals/lib", __dir__))
require "rails_observe/toolkit"
require "stringio"
require "tmpdir"
require_relative "support/fake_http_server"
require_relative "support/fake_adapters"
require_relative "support/fake_llm"

module ServerHelpers
  # Runs the block with a fake backend that answers with `handler`, and stops it afterwards.
  def with_server(handler = ->(_request) { [ 200, {}, "{}" ] })
    server = FakeHttpServer.new(&handler)
    yield server
  ensure
    server&.stop
  end

  def json_response(payload, status: 200)
    [ status, { "Content-Type" => "application/json" }, JSON.generate(payload) ]
  end

  # The single element of a list, failing the test if there is not exactly one.
  def only(list)
    assert_equal 1, list.size, "expected exactly one element, got #{list.inspect}"
    list.first
  end

  def audit_entries(io)
    io.string.lines.map { |line| JSON.parse(line) }
  end
end

class Minitest::Test
  include ServerHelpers

  Toolkit = RailsObserve::Toolkit
  Transport = RailsObserve::Toolkit::Transport
end

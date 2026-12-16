# Sends a reading-heavy mix of requests to the running Lobsters and prints latency per route.
#   ruby /lab/traffic.rb [--duration 60] [--url http://localhost:3000]
require "json"
require "net/http"
require "optparse"

options = { duration: 60, url: "http://localhost:3000" }
OptionParser.new do |parser|
  parser.on("--duration SECONDS", Integer) { |seconds| options[:duration] = seconds }
  parser.on("--url URL") { |url| options[:url] = url }
end.parse!

base = URI(options[:url])
ids = JSON.parse(File.read("/lab/ids.json"))

up = lambda do
  Net::HTTP.get_response(base.host, "/", base.port).code.to_i < 500
rescue SystemCallError, IOError
  false
end
warn "waiting for the app ..." until up.call || sleep(2)

http = Net::HTTP.start(base.host, base.port)
http.read_timeout = 60
timings = Hash.new { |hash, key| hash[key] = [] }
statuses = Hash.new { |hash, key| hash[key] = Hash.new(0) }

# [weight, label, path]
pick = lambda do
  [
    [ 20, "GET /", -> { "/" } ],
    [ 10, "GET /newest", -> { "/newest" } ],
    [ 8, "GET /recent", -> { "/recent" } ],
    [ 8, "GET /active", -> { "/active" } ],
    [ 8, "GET /comments", -> { "/comments" } ],
    [ 22, "GET /s/:short_id", -> { "/s/#{ids["stories"].sample}" } ],
    [ 6, "GET /u/:username", -> { "/u/#{ids["users"].sample}" } ],
    [ 6, "GET /t/:tag", -> { "/t/#{ids["tags"].sample}" } ],
    [ 4, "GET /search", -> { "/search?q=#{%w[rails ruby the code].sample}&what=stories&order=relevance" } ],
    [ 2, "GET /rss", -> { "/rss" } ],
    [ 2, "GET /nonexistent", -> { "/s/zzzzzz/nope" } ]
  ].flat_map { |weight, label, path| [ [ label, path ] ] * weight }.sample
end

finish = Process.clock_gettime(Process::CLOCK_MONOTONIC) + options[:duration]
while Process.clock_gettime(Process::CLOCK_MONOTONIC) < finish
  label, path = pick.call
  begin
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    response = http.request(Net::HTTP::Get.new(path.call, "Accept" => "text/html"))
    # Like a browser, follow one redirect (a story's short URL redirects to its slug); both requests count under the same label.
    response = http.request(Net::HTTP::Get.new(URI(response["location"]).request_uri, "Accept" => "text/html")) if %w[301 302].include?(response.code)
    timings[label] << (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000
    statuses[label][response.code] += 1
  rescue EOFError, Errno::ECONNRESET
    http = Net::HTTP.start(base.host, base.port)
  end
end

percentile = ->(values, pct) { values.sort[[ (values.size * pct).ceil - 1, 0 ].max] }
puts format("%-20s %6s %8s %8s  %s", "endpoint", "count", "p50 ms", "p95 ms", "statuses")
timings.sort_by { |_, values| -values.size }.each do |label, values|
  puts format("%-20s %6d %8.1f %8.1f  %s", label, values.size, percentile.(values, 0.5), percentile.(values, 0.95),
    statuses[label].map { |code, count| "#{code}:#{count}" }.join(" "))
end

# frozen_string_literal: true

# One-by-one deliver: the first call (token exchange included), and a call on a kept-alive connection.
#
#   ruby -Ilib bench/deliver.rb INFO_FILE      (see bench/run.sh)
require 'json'
require 'notify_fcm'

info = JSON.parse(File.read(ARGV[0]))
message = { 'token' => 'token1', 'notification' => { 'title' => 'x', 'body' => 'y' } }
client = NotifyFcm::Client.new(credentials: info['account'], endpoint: info['url'], token_uri: info['token_uri'],
                               ca_file: info['ca'])

def clock(kind = Process::CLOCK_MONOTONIC)
  Process.clock_gettime(kind)
end

def median_ms(values)
  (values.sort[values.size / 2] * 1000).round(3)
end

def measure
  started = clock
  cpu = clock(Process::CLOCK_PROCESS_CPUTIME_ID)
  objects = GC.stat(:total_allocated_objects)
  yield
  [clock - started, clock(Process::CLOCK_PROCESS_CPUTIME_ID) - cpu, GC.stat(:total_allocated_objects) - objects]
end

client.deliver(message)
first = Array.new(9) do
  NotifyFcm::TokenCache.clear
  client.close if client.respond_to?(:close)
  measure { client.deliver(message) }
end
cached = Array.new(60) { measure { client.deliver(message) } }
puts format('first call, token cache empty : %8.2f ms', median_ms(first.map(&:first)))
puts format('later call, token cached      : %8.2f ms  %6.0f us CPU  %5d objects', median_ms(cached.map(&:first)),
            cached.map { |run| run[1] }.sort[cached.size / 2] * 1e6, cached.map(&:last).sort[cached.size / 2])

# frozen_string_literal: true

# deliver_all throughput, CPU time and allocations per message at several concurrencies.
#
#   ruby -Ilib bench/throughput.rb INFO_FILE      (see bench/run.sh)
#
# Environment: N tokens per run (default 1000), CONCURRENCY comma list (default 1,8,16,32).
require 'json'
require 'notify_fcm'

info = JSON.parse(File.read(ARGV[0]))
count = (ENV['N'] || 1000).to_i
levels = (ENV['CONCURRENCY'] || '1,8,16,32').split(',').map(&:to_i)
message = { 'notification' => { 'title' => 'Hello', 'body' => 'Your order has shipped' },
            'data' => { 'order' => '12345' }, 'android' => { 'priority' => 'HIGH' } }
tokens = Array.new(count) { |index| "token#{index}:#{'a' * 140}" }

def clock(kind)
  Process.clock_gettime(kind)
end

puts format('%-12s %10s %12s %12s', 'concurrency', 'msg/s', 'CPU us/msg', 'objects/msg')
levels.each do |level|
  client = NotifyFcm::Client.new(credentials: info['account'], endpoint: info['url'], token_uri: info['token_uri'],
                                 ca_file: info['ca'], concurrency: level)
  client.deliver_all(tokens.first(level), message) # warm up: token exchange, JIT, connections
  runs = Array.new(3) do
    GC.start
    objects = GC.stat(:total_allocated_objects)
    cpu = clock(Process::CLOCK_PROCESS_CPUTIME_ID)
    wall = clock(Process::CLOCK_MONOTONIC)
    batch = client.deliver_all(tokens, message)
    raise 'the batch failed' unless batch.success?
    [count / (clock(Process::CLOCK_MONOTONIC) - wall), (clock(Process::CLOCK_PROCESS_CPUTIME_ID) - cpu) / count * 1e6,
     (GC.stat(:total_allocated_objects) - objects).to_f / count]
  end
  median = runs.transpose.map { |values| values.sort[1] }
  puts format('%-12d %10.1f %12.0f %12.0f', level, *median)
end

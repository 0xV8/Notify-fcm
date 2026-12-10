# frozen_string_literal: true

# Runs the test suite's Google emulator in its own process, so that a benchmark measures the client only.
#
#   ruby bench/emulator_server.rb INFO_FILE [LATENCY_MS]
#
# Writes the endpoint, token URI, CA file and a throw-away service account to INFO_FILE as JSON, then sleeps.
# LATENCY_MS (default 0) delays every send like an internet round trip would.
root = File.expand_path('..', __dir__)
$LOAD_PATH.unshift(File.join(root, 'test'), File.join(root, 'lib'))
require 'notify_fcm'
require 'support/google_emulator'

# The emulator with a fixed delay on the send route.
class LatencyEmulator < GoogleEmulator
  attr_accessor :latency

  private

  def route(request)
    sleep(latency) if latency && request.path.end_with?(':send')
    super
  end
end

account = TestServiceAccount.new
emulator = LatencyEmulator.new(account)
emulator.latency = ARGV[1].to_f / 1000 if ARGV[1]
File.write(ARGV[0], JSON.generate('url' => emulator.url, 'token_uri' => emulator.token_uri, 'ca' => TestTls.ca_file,
                                  'account' => account.to_h, 'project' => emulator.project_id))
sleep

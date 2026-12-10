# frozen_string_literal: true

# Package smoke (CC-24): run from outside the repository with GEM_HOME/GEM_PATH pointing at a directory that holds
# only the freshly installed notify_fcm gem. Uses nothing but the standard library.
require File.expand_path('support/google_emulator', __dir__)
require 'notify_fcm'

def check(condition, description)
  raise "package smoke failed: #{description}" unless condition
  puts "ok - #{description}"
end

loaded = $LOADED_FEATURES.grep(%r{/notify_fcm\.rb\z}).first
check(loaded && loaded.include?(ENV['GEM_HOME']), "notify_fcm was loaded from the installed gem (#{loaded})")

account = TestServiceAccount.new
emulator = GoogleEmulator.new(account)
begin
  options = { credentials: account.to_h, endpoint: emulator.url, token_uri: emulator.token_uri,
              ca_file: TestTls.ca_file }
  client = NotifyFcm::Client.new(**options)
  check(client.deliver('token' => 'ok-1', 'notification' => { 'title' => 'T' }).success?, 'NotifyFcm::Client#deliver')
  batch = client.deliver_all(%w[ok-1 unregistered-2 ok-3], 'notification' => { 'title' => 'T' })
  check(batch.complete? && batch.success_count == 2 && batch.invalid_tokens == ['unregistered-2'],
        'NotifyFcm::Client#deliver_all')

  $stderr = File.open(File::NULL, 'w')
  legacy = NOTIFY_FCM.new(account.to_h, endpoint: emulator.url, token_uri: emulator.token_uri, ca_file: TestTls.ca_file)
  $stderr = STDERR
  legacy.body = 'B'
  response = legacy.send_notification(%w[ok-1 ok-2])
  check(response[:status] == 'success' && response[:response]['success'] == 2, 'NOTIFY_FCM#send_notification')
  check(emulator.token_requests.size == 1, 'the access token was cached across clients')
ensure
  emulator.stop
end

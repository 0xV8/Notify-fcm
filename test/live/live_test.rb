# frozen_string_literal: true

# Opt-in checks against the real Google endpoints (NF-90); they need no credentials.
#   NOTIFY_FCM_LIVE=1 rake live
require_relative '../test_helper'

class LiveTest < NotifyFcmTest
  def setup
    skip 'set NOTIFY_FCM_LIVE=1 to run the live checks' unless ENV['NOTIFY_FCM_LIVE'] == '1'
  end

  # A runtime-generated key is unknown to Google, so the exchange must be answered with invalid_grant,
  # which proves that the request format itself is accepted.
  def test_NF_90_a_fake_service_account_is_rejected_by_the_real_token_endpoint
    client = NotifyFcm::Client.new(credentials: account.to_h)
    error = assert_raises(NotifyFcm::AuthenticationError) { client.deliver('token' => 'fake-token') }
    assert_includes error.message, 'invalid_grant'
  end

  # The real FCM answers a bad bearer with 401 UNAUTHENTICATED: one refresh, then AuthenticationError.
  def test_NF_90_a_bad_access_token_gets_the_real_401_shape_and_one_refresh
    calls = 0
    client = NotifyFcm::Client.new(token_provider: lambda { calls += 1; 'ya29.not-a-real-token' },
                                   project_id: 'notify-fcm-live-check')
    assert_raises(NotifyFcm::AuthenticationError) { client.deliver('token' => 'fake-token') }
    assert_equal 2, calls
  end
end

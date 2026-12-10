# frozen_string_literal: true

require_relative 'test_helper'

class RetryPolicyTest < NotifyFcmTest
  FCM = 'type.googleapis.com/google.firebase.fcm.v1.FcmError'

  def policy(random = 1.0, max_retries = 3, base = 1.0, max_delay = 30)
    NotifyFcm::RetryPolicy.new(max_retries, base, max_delay, lambda { random })
  end

  def fcm_result(status, code = nil, retry_after = nil)
    details = code ? [{ '@type' => FCM, 'errorCode' => code }] : []
    headers = retry_after ? { 'retry-after' => retry_after } : {}
    NotifyFcm::Result.new(status, JSON.generate('error' => { 'status' => 'X', 'details' => details }), headers, 'token', 't')
  end

  def test_NF_53_backoff_doubles_and_applies_jitter_between_half_and_full
    assert_in_delta 1.0, policy(1.0).error_delay(0), 0.0001
    assert_in_delta 2.0, policy(1.0).error_delay(1), 0.0001
    assert_in_delta 4.0, policy(1.0).error_delay(2), 0.0001
    assert_in_delta 0.5, policy(0.0).error_delay(0), 0.0001
    assert_in_delta 2.0, policy(0.0).error_delay(2), 0.0001
  end

  def test_NF_53_backoff_is_capped_by_max_retry_delay
    assert_in_delta 3.0, policy(1.0, 10, 1.0, 3).error_delay(8), 0.0001
  end

  def test_NF_53_default_random_stays_inside_the_jitter_window
    default = NotifyFcm::RetryPolicy.new(2, 1.0, 30)
    20.times do
      delay = default.error_delay(0)
      assert delay >= 0.5 && delay <= 1.0, delay.to_s
    end
  end

  def test_NF_53_no_retry_after_max_retries
    assert_nil policy(1.0, 2).error_delay(2)
    assert_nil policy(1.0, 0).error_delay(0)
    assert_nil policy(1.0, 2).result_delay(2, fcm_result(503))
  end

  def test_NF_53_only_listed_statuses_are_retried
    [429, 500, 502, 503, 504].each { |status| refute_nil policy.result_delay(0, fcm_result(status)), status }
    [200, 400, 401, 403, 404, 501, 505].each { |status| assert_nil policy.result_delay(0, fcm_result(status)), status }
  end

  def test_NF_53_quota_exceeded_is_never_retried
    assert_nil policy.result_delay(0, fcm_result(429, 'QUOTA_EXCEEDED', '1'))
    refute_nil policy.result_delay(0, fcm_result(429, 'OTHER'))
  end

  def test_NF_53_retry_after_is_a_lower_bound_and_an_upper_cut_off
    assert_in_delta 5.0, policy(1.0, 3, 1.0, 30).result_delay(0, fcm_result(503, nil, '5')), 0.0001
    assert_in_delta 4.0, policy(1.0, 3, 1.0, 30).result_delay(2, fcm_result(503, nil, '1')), 0.0001
    assert_nil policy(1.0, 3, 1.0, 30).result_delay(0, fcm_result(503, nil, '31'))
    assert_in_delta 30.0, policy(1.0, 3, 1.0, 30).result_delay(0, fcm_result(503, nil, '30')), 0.0001
    assert_in_delta 0.0, policy(1.0, 3, 0.0, 30).result_delay(0, fcm_result(503, nil, '0')), 0.0001
  end
end

# frozen_string_literal: true

require_relative 'test_helper'

class ResultTest < NotifyFcmTest
  FCM = 'type.googleapis.com/google.firebase.fcm.v1.FcmError'

  def fcm_result(status, document, type = 'token', headers = {})
    body = document.is_a?(String) ? document : JSON.generate(document)
    NotifyFcm::Result.new(status, body, headers, type, 'tok-1')
  end

  def fcm_failure(status, rpc_status, message, code = nil)
    error = { 'code' => status, 'message' => message, 'status' => rpc_status }
    error['details'] = [{ '@type' => FCM, 'errorCode' => code }] if code
    { 'error' => error }
  end

  def test_NF_60_success
    ok = fcm_result(200, 'name' => 'projects/p/messages/0:123%abc')
    assert ok.success?
    assert_equal 200, ok.status
    assert_equal 'projects/p/messages/0:123%abc', ok.name
    assert_equal '0:123%abc', ok.message_id
    assert_nil ok.error_code
    refute ok.retryable?
    refute ok.invalid_token?
    assert_equal 'projects/p/messages/0:123%abc', ok.raw['name']
  end

  def test_NF_60_success_without_a_json_body
    odd = fcm_result(200, 'OK')
    assert odd.success?
    assert_nil odd.name
    assert_nil odd.message_id
    assert_nil odd.raw
  end

  def test_NF_60_error_code_prefers_the_fcm_error_then_the_rpc_status_then_the_http_status
    assert_equal 'UNREGISTERED', fcm_result(404, fcm_failure(404, 'NOT_FOUND', 'x', 'UNREGISTERED')).error_code
    assert_equal 'NOT_FOUND', fcm_result(404, fcm_failure(404, 'NOT_FOUND', 'x')).error_code
    assert_equal 'HTTP_502', fcm_result(502, '<html>').error_code
    assert_equal 'HTTP_404', fcm_result(404, '{"error":"text"}').error_code
    assert_equal 'HTTP_500', fcm_result(500, '[1]').error_code
  end

  def test_NF_60_error_details_are_read_defensively
    assert_equal 'NOT_FOUND', fcm_result(404, 'error' => { 'status' => 'NOT_FOUND', 'details' => 'oops' }).error_code
    assert_equal 'NOT_FOUND', fcm_result(404, 'error' => { 'status' => 'NOT_FOUND', 'details' => ['x', {}] }).error_code
    other = [{ '@type' => 'type.googleapis.com/google.rpc.BadRequest', 'errorCode' => 'X' }]
    assert_equal 'NOT_FOUND', fcm_result(404, 'error' => { 'status' => 'NOT_FOUND', 'details' => other }).error_code
    numeric = [{ '@type' => FCM, 'errorCode' => 5 }]
    assert_equal 'NOT_FOUND', fcm_result(404, 'error' => { 'status' => 'NOT_FOUND', 'details' => numeric }).error_code
    assert_nil fcm_result(404, 'error' => { 'status' => 7, 'message' => 8 }).error_status
    assert_nil fcm_result(404, 'error' => { 'status' => 7, 'message' => 8 }).error_message
  end

  def test_NF_60_error_fields
    err = fcm_result(400, fcm_failure(400, 'INVALID_ARGUMENT', 'bad value', 'INVALID_ARGUMENT'))
    assert_equal 'INVALID_ARGUMENT', err.error_status
    assert_equal 'bad value', err.error_message
    assert err.fcm_error?
    refute fcm_result(401, fcm_failure(401, 'UNAUTHENTICATED', 'x')).fcm_error?
  end

  def test_NF_60_retryable_statuses
    [429, 500, 501, 502, 503, 504, 599].each { |status| assert fcm_result(status, '{}').retryable?, status }
    [200, 400, 401, 403, 404, 302, 600].each { |status| refute fcm_result(status, '{}').retryable?, status }
  end

  def test_NF_60_retry_after_parsing
    assert_equal 7, fcm_result(429, '{}', 'token', 'retry-after' => '7').retry_after
    assert_equal 0, fcm_result(429, '{}', 'token', 'retry-after' => ' 0 ').retry_after
    assert_nil fcm_result(429, '{}').retry_after
    assert_nil fcm_result(429, '{}', 'token', 'retry-after' => 'soon').retry_after
    future = (Time.now + 120).httpdate
    assert_in_delta 120, fcm_result(429, '{}', 'token', 'retry-after' => future).retry_after, 3
    past = (Time.now - 120).httpdate
    assert_equal 0, fcm_result(429, '{}', 'token', 'retry-after' => past).retry_after
  end

  def test_NF_60_invalid_token_for_token_and_fid_targets
    unregistered = fcm_failure(404, 'NOT_FOUND', 'x', 'UNREGISTERED')
    bad_token = fcm_failure(400, 'INVALID_ARGUMENT', 'The registration token is not a valid FCM registration token',
                        'INVALID_ARGUMENT')
    %w[token fid].each do |type|
      assert fcm_result(404, unregistered, type).invalid_token?, type
      assert fcm_result(400, bad_token, type).invalid_token?, type
    end
    %w[topic condition].each do |type|
      refute fcm_result(404, unregistered, type).invalid_token?, type
      refute fcm_result(400, bad_token, type).invalid_token?, type
    end
  end

  def test_NF_60_the_token_text_must_start_the_message_and_no_bad_request_detail_may_be_present
    text = 'The registration token is not a valid FCM registration token'
    fcm = { '@type' => FCM, 'errorCode' => 'INVALID_ARGUMENT' }
    bad_request = { '@type' => 'type.googleapis.com/google.rpc.BadRequest' }
    base = { 'status' => 'INVALID_ARGUMENT' }
    assert fcm_result(400, 'error' => base.merge('message' => text, 'details' => [fcm])).invalid_token?
    refute fcm_result(400, 'error' => base.merge('message' => text, 'details' => [bad_request, fcm])).invalid_token?
    refute fcm_result(400, 'error' => base.merge('message' => "Invalid value \"#{text}\"", 'details' => [fcm])).invalid_token?
    refute fcm_result(400, 'error' => base.merge('message' => "x #{text}", 'details' => [fcm])).invalid_token?
    assert fcm_result(400, 'error' => base.merge('message' => text, 'details' => [fcm, 'junk'])).invalid_token?
  end

  def test_NF_53_quota_exceeded_retry_after_is_at_least_sixty_seconds
    quota = fcm_failure(429, 'RESOURCE_EXHAUSTED', 'x', 'QUOTA_EXCEEDED')
    assert_equal 60, fcm_result(429, quota).retry_after
    assert_equal 60, fcm_result(429, quota, 'token', 'retry-after' => '0').retry_after
    assert_equal 120, fcm_result(429, quota, 'token', 'retry-after' => '120').retry_after
    assert_equal 5, fcm_result(503, fcm_failure(503, 'UNAVAILABLE', 'x', 'UNAVAILABLE'), 'token', 'retry-after' => '5').retry_after
  end

  def test_NF_13_inspect_does_not_print_the_response
    echo = fcm_result(400, 'error' => { 'status' => 'INVALID_ARGUMENT', 'message' => 'Bearer SECRET-xyz' })
    refute_includes echo.inspect, 'SECRET'
    assert_includes echo.inspect, 'INVALID_ARGUMENT'
  end

  def test_NF_61_retry_tokens_are_pending_plus_retryable_in_input_order
    ok = fcm_result(200, 'name' => 'projects/p/messages/1')
    down = fcm_result(503, fcm_failure(503, 'UNAVAILABLE', 'x', 'UNAVAILABLE'))
    gone = fcm_result(404, fcm_failure(404, 'NOT_FOUND', 'x', 'UNREGISTERED'))
    batch = NotifyFcm::BatchResult.new(%w[a b c d e], [ok, down, nil, gone, nil], RuntimeError.new('x'))
    assert_equal %w[b c e], batch.retry_tokens
    assert_equal %w[c e], batch.pending_tokens
    assert_empty NotifyFcm::BatchResult.new(%w[a], [ok], nil).retry_tokens
    assert_includes batch.inspect, 'tokens=5'
  end

  def test_NF_60_payload_errors_are_never_invalid_tokens
    payload = fcm_failure(400, 'INVALID_ARGUMENT', 'Invalid value at message.data', 'INVALID_ARGUMENT')
    refute fcm_result(400, payload).invalid_token?
    no_message = { 'error' => { 'status' => 'INVALID_ARGUMENT', 'details' => [{ '@type' => FCM, 'errorCode' => 'INVALID_ARGUMENT' }] } }
    refute fcm_result(400, no_message).invalid_token?
    refute fcm_result(403, fcm_failure(403, 'PERMISSION_DENIED', 'x', 'SENDER_ID_MISMATCH')).invalid_token?
    refute fcm_result(401, fcm_failure(401, 'UNAUTHENTICATED', 'x', 'THIRD_PARTY_AUTH_ERROR')).invalid_token?
    refute fcm_result(500, fcm_failure(500, 'INTERNAL', 'x', 'INTERNAL')).invalid_token?
    refute fcm_result(400, 'error' => { 'message' => 'not a valid FCM registration token' }).invalid_token?
  end

  def test_NF_54_authentication_classification
    assert fcm_result(401, fcm_failure(401, 'UNAUTHENTICATED', 'x')).unauthenticated?
    refute fcm_result(401, fcm_failure(401, 'UNAUTHENTICATED', 'x', 'THIRD_PARTY_AUTH_ERROR')).unauthenticated?
    refute fcm_result(403, fcm_failure(403, 'UNAUTHENTICATED', 'x')).unauthenticated?
    refute fcm_result(401, fcm_failure(401, 'PERMISSION_DENIED', 'x')).unauthenticated?
    assert fcm_result(403, fcm_failure(403, 'PERMISSION_DENIED', 'x')).permission_denied?
    refute fcm_result(403, fcm_failure(403, 'PERMISSION_DENIED', 'x', 'SENDER_ID_MISMATCH')).permission_denied?
    refute fcm_result(401, fcm_failure(401, 'PERMISSION_DENIED', 'x')).permission_denied?
    refute fcm_result(403, fcm_failure(403, 'NOT_FOUND', 'x')).permission_denied?
  end

  def test_token_is_only_reported_for_token_and_fid_targets
    assert_equal 'tok-1', fcm_result(200, '{}', 'token').token
    assert_equal 'tok-1', fcm_result(200, '{}', 'fid').token
    assert_nil fcm_result(200, '{}', 'topic').token
  end

  def test_NF_61_batch_result_accessors
    ok = fcm_result(200, 'name' => 'projects/p/messages/1')
    gone = NotifyFcm::Result.new(404, JSON.generate(fcm_failure(404, 'NOT_FOUND', 'x', 'UNREGISTERED')), {}, 'token', 'tok-2')
    batch = NotifyFcm::BatchResult.new(%w[tok-1 tok-2 tok-3], [ok, gone, nil], nil)
    assert batch.complete?
    refute batch.success?
    assert_equal 1, batch.success_count
    assert_equal 1, batch.failure_count
    assert_equal ['tok-2'], batch.invalid_tokens
    assert_equal ['tok-3'], batch.pending_tokens
    assert_nil batch.error
    assert_equal 3, batch.results.size
  end

  def test_NF_61_batch_result_success_and_error_states
    ok = fcm_result(200, 'name' => 'projects/p/messages/1')
    assert NotifyFcm::BatchResult.new(['tok-1'], [ok], nil).success?
    assert NotifyFcm::BatchResult.new([], [], nil).success?
    failed = NotifyFcm::BatchResult.new(['tok-1'], [nil], RuntimeError.new('x'))
    refute failed.complete?
    refute failed.success?
    assert_equal ['tok-1'], failed.pending_tokens
    assert_kind_of RuntimeError, failed.error
  end

  # NF-13: every field comes from the filtered document, and a token that occurs twice in one String is replaced twice.
  def test_NF_13_every_result_field_is_filtered_and_a_repeated_token_is_replaced_each_time
    secret = 'ya29.a/b+c'
    failure = { 'error' => { 'code' => 400, 'message' => "#{secret} and #{secret}", 'status' => secret,
                             'details' => [{ '@type' => FCM, 'errorCode' => secret }] } }
    result = NotifyFcm::Result.new(400, JSON.generate(failure), {}, 'token', 'tok-1', [secret])
    assert_equal '[FILTERED] and [FILTERED]', result.error_message
    assert_equal %w[[FILTERED] [FILTERED]], [result.error_status, result.error_code]
    ok = NotifyFcm::Result.new(200, JSON.generate('name' => "projects/p/messages/#{secret}"), {}, 'token', 'tok-1', [secret])
    assert_equal ['projects/p/messages/[FILTERED]', '[FILTERED]'], [ok.name, ok.message_id]
  end

  # NF-31: a JSON escape that decodes to invalid UTF-8 (a lone surrogate) is replaced like an invalid byte, so
  # filtering it, and the error text built from the Result, cannot raise on any Ruby.
  def test_NF_31_a_lone_surrogate_escape_in_the_answer_is_replaced_before_filtering
    body = '{"error":{"code":400,"message":"\\udc80 ya29.x","status":"INVALID_ARGUMENT"}}'
    result = NotifyFcm::Result.new(400, body, {}, 'token', 'tok-1', ['ya29.x'])
    assert result.error_message.valid_encoding?
    assert_match(/\A�+ \[FILTERED\]\z/, result.error_message)
  end
end

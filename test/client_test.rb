# frozen_string_literal: true

require_relative 'test_helper'

class ClientTest < NotifyFcmTest
  MESSAGE = { 'notification' => { 'title' => 'T' } }.freeze

  def setup_client(overrides = {})
    @emulator = start_emulator
    @client = build_client(@emulator, overrides)
  end

  def deliver(token, extra = {})
    @client.deliver({ 'token' => token, 'notification' => { 'title' => 'T', 'body' => 'B' } }.merge(extra))
  end

  def sends
    @emulator.send_requests
  end

  # --- configuration -------------------------------------------------------------------------------------------

  def test_NF_50_numeric_options_are_validated
    emulator = start_emulator
    { concurrency: 0, max_retries: -1, open_timeout: 0, read_timeout: -1, write_timeout: 0, retry_base_delay: -1,
      max_retry_delay: -0.5 }.each do |name, value|
      assert_raises(ArgumentError, name.to_s) { build_client(emulator, name => value) }
    end
    ['8', nil, 1.5].each { |value| assert_raises(ArgumentError) { build_client(emulator, concurrency: value) } }
    assert_raises(ArgumentError) { build_client(emulator, read_timeout: 'x') }
    assert_raises(ArgumentError) { build_client(emulator, retry_base_delay: nil) }
    assert_match(/Integer/, assert_raises(ArgumentError) { build_client(emulator, max_retries: 1.5) }.message)
    assert_kind_of NotifyFcm::Client, build_client(emulator, max_retries: 0, retry_base_delay: 0, max_retry_delay: 0)
  end

  def test_NF_50_configuration_errors
    emulator = start_emulator
    assert_raises(NotifyFcm::ConfigurationError) { build_client(emulator, endpoint: 'http://127.0.0.1:1') }
    assert_raises(NotifyFcm::ConfigurationError) { build_client(emulator, token_uri: 'http://127.0.0.1:1/token') }
    assert_raises(NotifyFcm::ConfigurationError) { build_client(emulator, ca_file: '/nonexistent/ca.pem') }
    assert_raises(NotifyFcm::ConfigurationError) { build_client(emulator, project_id: 'Bad/../Id') }
    assert_raises(NotifyFcm::ConfigurationError) { build_client(emulator, project_id: 5) }
    assert_raises(NotifyFcm::ConfigurationError) do
      build_client(emulator, credentials: account.to_h('project_id' => nil))
    end
    assert_raises(NotifyFcm::LegacyApiKeyError) { build_client(emulator, credentials: 'AIza' + 'b' * 35) }
    with_env('GOOGLE_APPLICATION_CREDENTIALS', nil) do
      assert_raises(NotifyFcm::ConfigurationError) { build_client(emulator, credentials: nil) }
    end
  end

  def test_NF_50_project_id_option_overrides_the_credentials
    emulator = start_emulator(project_id: 'other-project')
    client = build_client(emulator, project_id: 'other-project')
    assert_equal 'other-project', client.project_id
    assert client.deliver('token' => 'ok-1').success?
    assert_equal 'test-project', build_client(emulator).project_id
  end

  def test_NF_23_token_provider_rules
    emulator = start_emulator
    provider = lambda { 'tok' }
    options = { token_provider: provider, project_id: 'test-project', endpoint: emulator.url, ca_file: TestTls.ca_file }
    assert_kind_of NotifyFcm::Client, NotifyFcm::Client.new(**options)
    assert_raises(NotifyFcm::ConfigurationError) { NotifyFcm::Client.new(**options.merge(credentials: account.to_h)) }
    assert_raises(NotifyFcm::ConfigurationError) { NotifyFcm::Client.new(**options.merge(project_id: nil)) }
    assert_raises(NotifyFcm::ConfigurationError) { NotifyFcm::Client.new(**options.merge(token_provider: 'not callable')) }
  end

  def test_NF_50_inspect_shows_only_project_and_identity
    setup_client
    assert_equal "#<NotifyFcm::Client project_id=test-project client_email=#{account.client_email}>", @client.inspect
    provided = NotifyFcm::Client.new(token_provider: lambda { 'tok' }, project_id: 'p1', endpoint: @emulator.url)
    assert_match(/\A#<NotifyFcm::Client project_id=p1 token_provider=Proc>\z/, provided.inspect)
    assert_equal account.client_email, @client.client_email
    assert_nil provided.client_email
  end

  # --- request format ------------------------------------------------------------------------------------------

  def test_NF_51_request_format
    setup_client
    result = deliver('ok-1')
    assert result.success?
    assert_match(%r{\Aprojects/test-project/messages/}, result.name)
    request = sends.first
    assert_equal ['POST', '/v1/projects/test-project/messages:send'], [request.verb, request.path]
    assert_equal({ 'message' => { 'token' => 'ok-1', 'notification' => { 'title' => 'T', 'body' => 'B' } } },
                 request.json)
    assert_equal 'Bearer ya29.emulated-1', request.headers['authorization']
    assert_equal 'application/json; charset=UTF-8', request.headers['content-type']
    assert_equal "notify_fcm/#{NotifyFcm::VERSION}", request.headers['user-agent']
  end

  def test_NF_51_validate_only_clients_send_the_flag
    setup_client(validate_only: true)
    assert deliver('ok-1').success?
    assert_equal true, sends.first.json['validate_only']
    setup_client(validate_only: false)
    deliver('ok-1')
    refute sends.first.json.key?('validate_only')
  end

  def test_NF_51_other_targets_are_sent_as_given
    setup_client
    assert @client.deliver('topic' => '/topics/news').success?
    assert @client.deliver('condition' => "'a' in topics").success?
    assert @client.deliver('fid' => 'ok-fid').success?
    assert_equal [{ 'topic' => 'news' }, { 'condition' => "'a' in topics" }, { 'fid' => 'ok-fid' }],
                 sends.map { |request| request.json['message'] }
  end

  def test_NF_51_invalid_messages_raise_before_any_request
    setup_client
    assert_raises(NotifyFcm::InvalidMessageError) { @client.deliver('notification' => {}) }
    assert_raises(NotifyFcm::InvalidMessageError) { @client.deliver('token' => 'a', 'data' => { 'n' => 1 }) }
    assert_empty sends
    assert_empty @emulator.token_requests
  end

  def test_NF_51_deliver_does_not_take_keyword_arguments
    assert_equal 1, NotifyFcm::Client.instance_method(:deliver).arity
    assert_equal(-3, NotifyFcm::Client.instance_method(:deliver_all).arity) # the target is optional
    refute NotifyFcm::Client.instance_method(:deliver).parameters.any? { |type, _| type.to_s.start_with?('key') }
  end

  def test_NF_51_the_caller_message_is_not_changed
    setup_client
    message = { token: 'ok-1', data: { a: 'b' } }
    @client.deliver(message)
    assert_equal({ token: 'ok-1', data: { a: 'b' } }, message)
  end

  # --- results -------------------------------------------------------------------------------------------------

  def test_NF_60_per_token_failures_are_results_not_exceptions
    setup_client
    gone = deliver('unregistered-1')
    assert_equal [404, 'UNREGISTERED', true], [gone.status, gone.error_code, gone.invalid_token?]
    bad = deliver('invalid_token-1')
    assert_equal ['INVALID_ARGUMENT', true], [bad.error_code, bad.invalid_token?]
    payload = deliver('payload_error-1')
    assert_equal ['INVALID_ARGUMENT', false], [payload.error_code, payload.invalid_token?]
    mismatch = deliver('sender_mismatch-1')
    assert_equal ['SENDER_ID_MISMATCH', false], [mismatch.error_code, mismatch.invalid_token?]
    assert_equal 'unregistered-1', gone.token
  end

  def test_NF_54_third_party_auth_error_is_an_ordinary_result_without_refresh
    setup_client
    result = deliver('third_party-1')
    assert_equal ['THIRD_PARTY_AUTH_ERROR', 401], [result.error_code, result.status]
    assert_equal 1, @emulator.token_requests.size
    assert_equal 1, sends.size
  end

  def test_NF_53_other_http_responses_become_results
    setup_client(max_retries: 0)
    assert_equal 'HTTP_302', deliver('redirect-1').error_code
    assert_equal 'HTTP_502', deliver('html-1').error_code
    odd = deliver('non_json-1')
    assert odd.success?
    assert_nil odd.name
  end

  def test_NF_60_unknown_project_is_a_not_found_result
    emulator = start_emulator
    client = build_client(emulator, project_id: 'nope')
    result = client.deliver('token' => 'ok-1')
    assert_equal ['NOT_FOUND', false], [result.error_code, result.invalid_token?]
  end

  # --- authentication ------------------------------------------------------------------------------------------

  def test_NF_54_a_rejected_access_token_is_refreshed_once_and_the_request_repeated
    setup_client
    assert deliver('ok-1').success?
    @emulator.revoke_tokens
    assert deliver('ok-2').success?
    assert_equal 2, @emulator.token_requests.size
    assert_equal ['Bearer ya29.emulated-1', 'Bearer ya29.emulated-1', 'Bearer ya29.emulated-2'],
                 sends.map { |request| request.headers['authorization'] }
  end

  def test_NF_54_the_refresh_does_not_use_up_a_retry
    setup_client(max_retries: 0)
    deliver('ok-1')
    @emulator.revoke_tokens
    assert deliver('ok-2').success?
  end

  def test_NF_54_a_second_rejection_raises_authentication_error
    setup_client
    @emulator.script('unauth-twice', [:unauthenticated, :unauthenticated])
    error = assert_raises(NotifyFcm::AuthenticationError) { @client.deliver('token' => 'unauth-twice') }
    assert_match(/again after a refresh/, error.message)
    assert_equal 2, @emulator.token_requests.size
    assert_equal 2, sends.size
  end

  def test_NF_54_permission_denied_without_fcm_error_raises
    setup_client
    error = assert_raises(NotifyFcm::AuthenticationError) { deliver('permission_denied-1') }
    assert_match(/permission denied/, error.message)
    assert_equal 1, sends.size
  end

  def test_NF_21_token_exchange_failure_is_raised_by_deliver
    emulator = start_emulator
    wrong = TestServiceAccount.new(key: TestServiceAccount.other_key)
    client = NotifyFcm::Client.new(**client_options(emulator, credentials: wrong.to_h))
    assert_raises(NotifyFcm::AuthenticationError) { client.deliver('token' => 'ok-1') }
    assert_empty sends_for(emulator)
  end

  def sends_for(emulator)
    emulator.send_requests
  end

  def test_NF_23_token_provider_is_called_again_after_a_401_and_the_second_failure_raises
    emulator = start_emulator
    calls = 0
    provider = lambda { calls += 1; 'not-a-valid-token' }
    client = NotifyFcm::Client.new(token_provider: provider, project_id: 'test-project', endpoint: emulator.url,
                                   ca_file: TestTls.ca_file)
    assert_raises(NotifyFcm::AuthenticationError) { client.deliver('token' => 'ok-1') }
    assert_equal 2, calls
    assert_equal 2, emulator.send_requests.size
  end

  def test_NF_23_token_provider_values_are_used_as_bearer_tokens
    setup_client
    deliver('ok-1')
    issued = @emulator.issued_tokens.first
    provided = NotifyFcm::Client.new(token_provider: lambda { issued }, project_id: 'test-project',
                                     endpoint: @emulator.url, ca_file: TestTls.ca_file)
    assert provided.deliver('token' => 'ok-2').success?
    assert_equal "Bearer #{issued}", sends.last.headers['authorization']
    assert_equal 1, @emulator.token_requests.size
  end

  def test_NF_23_errors_from_the_token_provider_propagate
    emulator = start_emulator
    client = NotifyFcm::Client.new(token_provider: lambda { raise IOError, 'vault down' }, project_id: 'p',
                                   endpoint: emulator.url, ca_file: TestTls.ca_file)
    error = assert_raises(NotifyFcm::AuthenticationError) { client.deliver('token' => 'ok-1') }
    assert_kind_of IOError, error.original
    assert_equal 'token_provider raised IOError', error.message
    assert_nil error.cause if error.respond_to?(:cause)
  end

  # --- retries -------------------------------------------------------------------------------------------------

  def test_NF_53_server_errors_are_retried_until_they_succeed
    setup_client
    @emulator.script('flaky', [:unavailable, :internal, :ok])
    assert @client.deliver('token' => 'flaky').success?
    assert_equal 3, sends.size
  end

  def test_NF_53_retries_stop_at_max_retries_and_the_last_result_is_returned
    setup_client(max_retries: 2)
    @emulator.script('down', [:unavailable] * 5)
    result = @client.deliver('token' => 'down')
    assert_equal ['UNAVAILABLE', true, 503], [result.error_code, result.retryable?, result.status]
    assert_equal 3, sends.size
  end

  def test_NF_53_max_retries_zero_means_a_single_attempt
    setup_client(max_retries: 0)
    @emulator.script('down', [:unavailable] * 2)
    assert_equal 503, @client.deliver('token' => 'down').status
    assert_equal 1, sends.size
  end

  def test_NF_53_quota_exceeded_is_returned_immediately_with_retry_after
    setup_client
    result = deliver('quota-1')
    assert_equal ['QUOTA_EXCEEDED', true, 60], [result.error_code, result.retryable?, result.retry_after]
    assert_equal 1, sends.size
  end

  def test_NF_53_a_long_retry_after_defers_to_the_caller
    emulator = start_emulator(retry_after: '120')
    client = build_client(emulator)
    result = client.deliver('token' => 'unavailable-1')
    assert_equal 120, result.retry_after
    assert_equal 1, emulator.send_requests.size
  end

  def test_NF_53_a_short_retry_after_is_waited_for
    emulator = start_emulator(retry_after: '1')
    client = build_client(emulator, max_retry_delay: 5)
    emulator.script('wait', [:unavailable, :ok])
    started = Time.now
    assert client.deliver('token' => 'wait').success?
    assert_operator Time.now - started, :>=, 1.0
  end

  def test_NF_53_bad_gateway_pages_are_retried_then_returned
    setup_client(max_retries: 1)
    result = deliver('html-1')
    assert_equal ['HTTP_502', true], [result.error_code, result.retryable?]
    assert_equal 2, sends.size
  end

  def test_NF_53_transport_errors_are_retried
    setup_client(max_retries: 2)
    @emulator.script('flap', [:hangup, :hangup, :ok])
    assert @client.deliver('token' => 'flap').success?
    assert_equal 3, sends.size
  end

  def test_NF_53_transport_errors_are_raised_after_the_retries_are_used
    setup_client(max_retries: 1)
    error = assert_raises(NotifyFcm::TransportError) { deliver('hangup-1') }
    assert_kind_of IOError, error.original
    assert_equal 2, sends.size
  end

  def test_NF_31_malformed_responses_raise_transport_errors
    setup_client(max_retries: 0)
    assert_raises(NotifyFcm::TransportError) { deliver('garbage-1') }
    assert_equal 1, sends.size
  end

  def test_NF_30_a_slow_server_hits_the_read_timeout
    setup_client(max_retries: 0, read_timeout: 0.2)
    @emulator.slow_seconds = 0.8
    started = Time.now
    error = assert_raises(NotifyFcm::TransportError) { deliver('slow-1') }
    assert_kind_of Timeout::Error, error.original
    assert_operator Time.now - started, :<, 0.75
  end

  # --- thread safety ---------------------------------------------------------------------------------------------

  def test_NF_50_a_client_can_be_shared_between_threads
    setup_client
    results = values_of(Array.new(6) { |index| Thread.new { @client.deliver('token' => "ok-#{index}") } })
    assert results.all?(&:success?)
    assert_equal 6, sends.size
  end

  # --- NF-32: a 200 whose body is lost is still a delivery ---------------------------------------------------------

  def test_NF_32_a_cut_off_body_after_a_200_is_a_successful_result_and_is_never_retried
    setup_client(max_retries: 3)
    %w[truncated-1 gzip_garbage-1 oversize-1 bad_length-1].each do |token|
      result = deliver(token)
      assert result.success?, token
      assert_nil result.name, token
      assert_nil result.message_id, token
    end
    assert_equal 4, sends.size
  end

  def test_NF_32_a_body_that_stalls_past_the_read_timeout_is_one_send
    setup_client(max_retries: 3, read_timeout: 0.2)
    @emulator.slow_seconds = 0.6
    result = deliver('stalled_body-1')
    assert result.success?
    assert_nil result.message_id
    assert_equal 1, sends.size
  end

  def test_NF_32_losing_the_response_before_the_status_line_is_still_retried
    setup_client(max_retries: 1)
    assert_raises(NotifyFcm::TransportError) { deliver('garbage-1') }
    assert_equal 2, sends.size
  end

  # --- NF-53: quota retry_after ------------------------------------------------------------------------------------

  def test_NF_53_quota_retry_after_is_at_least_a_minute_with_or_without_the_header
    [['0', 60], [nil, 60], ['120', 120], ['30', 60]].each do |header, expected|
      emulator = start_emulator(retry_after: header)
      result = build_client(emulator).deliver('token' => 'quota-1')
      assert_equal expected, result.retry_after, header.inspect
    end
  end

  # --- NF-60: a payload error that quotes the token text ----------------------------------------------------------

  def test_NF_60_a_payload_error_quoting_the_token_text_is_not_an_invalid_token
    setup_client
    result = deliver('quoting_payload-1')
    assert_equal ['INVALID_ARGUMENT', false], [result.error_code, result.invalid_token?]
    batch = build_client(@emulator, concurrency: 1).deliver_all(%w[quoting_payload-1 ok-2 ok-3 ok-4], MESSAGE)
    assert_empty batch.invalid_tokens
    assert_kind_of NotifyFcm::RequestError, batch.error
    assert_equal 1, batch.results.compact.size
  end

  # --- NF-13: server text never carries the secrets ----------------------------------------------------------------

  def test_NF_13_an_echoing_token_endpoint_does_not_leak_the_assertion
    emulator = start_emulator
    emulator.echo_assertion = true
    client = build_client(emulator)
    error = assert_raises(NotifyFcm::AuthenticationError) { client.deliver('token' => 'ok-1') }
    assertion = emulator.token_requests.first.form['assertion']
    assert_includes error.message, '[FILTERED]'
    refute_includes error.message, assertion
    refute_includes error.inspect, assertion
    batch = client.deliver_all(%w[ok-1], MESSAGE)
    refute_includes batch.error.message, assertion
    refute_includes batch.inspect, assertion
  end

  def test_NF_13_an_echoing_fcm_error_does_not_leak_the_access_token
    setup_client(concurrency: 1)
    error = assert_raises(NotifyFcm::AuthenticationError) { deliver('echo_forbidden-1') }
    secret = @emulator.issued_tokens.first
    refute_includes error.message, secret
    assert_includes error.message, '[FILTERED]'
    batch = @client.deliver_all(%w[echo_payload-1], MESSAGE)
    refute_includes batch.error.message, secret
    assert_includes batch.error.message, '[FILTERED]'
    [batch.inspect, batch.error.inspect, batch.results.first.inspect, @client.inspect].each do |text|
      refute_includes text, secret
    end
    batch = @client.deliver_all(%w[echo_forbidden-1], MESSAGE)
    refute_includes batch.error.message, secret
  end

  def test_NF_13_a_result_never_shows_the_access_token_the_server_echoed
    setup_client(concurrency: 1)
    result = deliver('echo_payload-1')
    secret = @emulator.issued_tokens.first
    assert_includes result.error_message, '[FILTERED]'
    assert_equal 'Token Bearer [FILTERED] denied', result.error_message
    assert_equal 400, result.status
    refute_includes JSON.generate(result.raw), secret
    refute_includes result.inspect, secret
    batch = @client.deliver_all(%w[echo_payload-2], MESSAGE)
    batch.results.each do |each|
      assert_equal 'Token Bearer [FILTERED] denied', each.error_message
      refute_includes JSON.generate(each.raw), secret
    end
  end

  def test_NF_13_a_result_filters_a_token_the_server_escaped_in_its_json
    secret = 'ab/cd+ef/gh=='
    @emulator = start_emulator
    @emulator.accept_token(secret)
    client = build_client(@emulator, credentials: nil, project_id: @emulator.project_id, token_provider: lambda { secret })
    result = client.deliver('token' => 'echo_escaped-1', 'notification' => { 'title' => 'T' })
    assert_equal 'Token [FILTERED] denied', result.error_message
    meta = result.raw['error']['details'].first['meta']
    assert_equal({ '[FILTERED]' => ['[FILTERED]'] }, meta)
    refute_includes JSON.generate(result.raw), secret
    batch = client.deliver_all(%w[echo_escaped-2], MESSAGE)
    assert_equal({ '[FILTERED]' => ['[FILTERED]'] }, batch.results.first.raw['error']['details'].first['meta'])
  end

  # --- NF-52: interrupting deliver_all leaves nothing running ------------------------------------------------------

  def test_NF_52_a_timeout_stops_the_batch_and_every_worker
    setup_client(concurrency: 2)
    @emulator.slow_seconds = 0.3
    tokens = Array.new(20) { |index| "slow-#{index}" }
    assert_raises(Timeout::Error) { Timeout.timeout(0.5) { @client.deliver_all(tokens, MESSAGE) } }
    assert_empty worker_threads
    count = sends.size
    assert_operator count, :<, 20
    sleep 1.0
    assert_equal count, sends.size
    assert_empty worker_threads
  end

  def test_NF_52_a_timeout_wakes_workers_that_wait_for_a_retry
    setup_client(concurrency: 2, max_retries: 3, retry_base_delay: 20, max_retry_delay: 40)
    @emulator.retry_after = nil
    tokens = %w[unavailable-1 unavailable-2]
    started = Time.now
    assert_raises(Timeout::Error) { Timeout.timeout(0.5) { @client.deliver_all(tokens, MESSAGE) } }
    assert_operator Time.now - started, :<, 3
    assert_empty worker_threads
    assert_equal 2, sends.size
  end

  # --- NF-24: access tokens must be b64token --------------------------------------------------------------------

  EVIL = "tok\r\nX-Evil: 1"

  def test_NF_24_a_token_provider_cannot_inject_headers
    emulator = start_emulator
    client = NotifyFcm::Client.new(token_provider: lambda { EVIL }, project_id: 'test-project',
                                   endpoint: emulator.url, ca_file: TestTls.ca_file)
    error = assert_raises(NotifyFcm::AuthenticationError) { client.deliver('token' => 'ok-1') }
    refute_includes error.message, 'X-Evil'
    refute_includes error.message, "\r"
    batch = client.deliver_all(%w[ok-1], MESSAGE)
    assert_kind_of NotifyFcm::AuthenticationError, batch.error
    assert_empty emulator.send_requests
    refute(emulator.server.requests.any? { |request| request.headers.key?('x-evil') })
  end

  def test_NF_24_a_token_endpoint_cannot_inject_headers
    setup_client
    ["bad\ntoken", EVIL, 'with space', 'a;b', ''].each do |bad|
      NotifyFcm::TokenCache.clear
      @emulator.script_token_replies([[200, {}, JSON.generate('access_token' => bad, 'expires_in' => 3600)]])
      error = assert_raises(NotifyFcm::AuthenticationError) { deliver('ok-1') }
      refute_includes error.message, 'X-Evil'
      refute_includes error.message, 'bad'
    end
    assert_empty sends
  end

  def test_NF_24_valid_b64token_characters_are_accepted
    emulator = start_emulator
    token = 'ya29.A-b_c~d+e/f=='
    client = NotifyFcm::Client.new(token_provider: lambda { token }, project_id: 'test-project',
                                   endpoint: emulator.url, ca_file: TestTls.ca_file)
    assert_raises(NotifyFcm::AuthenticationError) { client.deliver('token' => 'ok-1') } # the emulator does not know it
    assert_equal "Bearer #{token}", emulator.send_requests.first.headers['authorization']
  end
end

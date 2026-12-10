# frozen_string_literal: true

require_relative 'test_helper'

# Round 2 of the review: token validation, stopped batches, fatal worker exceptions, malformed server text.
class BatchHardeningTest < NotifyFcmTest
  MESSAGE = { 'notification' => { 'title' => 'T', 'body' => 'B' } }.freeze
  BAD_UTF8 = "ab\xff".dup.force_encoding(Encoding::UTF_8)

  def setup_client(overrides = {})
    @emulator = start_emulator
    @client = build_client(@emulator, overrides)
  end

  def provider_client(emulator, provider)
    NotifyFcm::Client.new(token_provider: provider, project_id: 'test-project', endpoint: emulator.url,
                          ca_file: TestTls.ca_file, concurrency: 3)
  end

  def legacy_for(emulator)
    fcm = nil
    capture_stderr do
      fcm = NOTIFY_FCM.new(emulator.account.to_h, endpoint: emulator.url, token_uri: emulator.token_uri,
                                                  ca_file: TestTls.ca_file, concurrency: 1)
    end
    fcm.body = 'B'
    fcm
  end

  # --- S1: a bad token from the provider is an AuthenticationError whatever its class or encoding -------------

  def test_NF_24_any_bad_token_value_is_an_authentication_error_and_a_batch_still_returns
    emulator = start_emulator
    ['bad token', BAD_UTF8, 'ab'.encode(Encoding::UTF_16LE), 12_345, "café"].each do |bad|
      client = provider_client(emulator, lambda { bad })
      assert_raises(NotifyFcm::AuthenticationError, bad.inspect) { client.deliver('token' => 'ok-1') }
      batch = client.deliver_all(%w[ok-1 ok-2], MESSAGE)
      assert_kind_of NotifyFcm::AuthenticationError, batch.error
      assert_equal %w[ok-1 ok-2], batch.pending_tokens
    end
    assert_empty emulator.send_requests
  end

  def test_NF_24_a_token_endpoint_returning_a_non_ascii_or_invalid_token_is_an_authentication_error
    setup_client
    [JSON.generate('access_token' => "café", 'expires_in' => 3600),
     "{\"access_token\":\"a\xff\",\"expires_in\":3600}".b].each do |body|
      NotifyFcm::TokenCache.clear
      @emulator.script_token_replies([[200, {}, body]])
      assert_raises(NotifyFcm::AuthenticationError) { @client.deliver('token' => 'ok-1') }
    end
    assert_empty @emulator.send_requests
  end

  # --- S4: invalid UTF-8 in server text -------------------------------------------------------------------------

  def test_NF_31_invalid_utf8_in_a_per_token_error_is_an_ordinary_result
    setup_client(concurrency: 1)
    batch = @client.deliver_all(%w[ok-1 garbled_notfound-2 ok-3], MESSAGE)
    assert_nil batch.error
    assert_equal [200, 404, 200], batch.results.map(&:status)
    assert_equal 'UNREGISTERED', batch.results[1].error_code
    assert batch.results[1].error_message.valid_encoding?
    assert_equal ['garbled_notfound-2'], batch.invalid_tokens
  end

  def test_NF_31_invalid_utf8_in_a_request_level_error_stops_the_batch_with_a_request_error
    setup_client(concurrency: 1)
    batch = @client.deliver_all(%w[ok-1 garbled_payload-2 ok-3], MESSAGE)
    assert_kind_of NotifyFcm::RequestError, batch.error
    assert batch.error.message.valid_encoding?
    assert_equal ['ok-3'], batch.pending_tokens
    assert_equal [true, false], batch.results.compact.map(&:success?)
  end

  def test_NF_31_invalid_utf8_in_a_permission_error_is_an_authentication_error
    setup_client
    error = assert_raises(NotifyFcm::AuthenticationError) { @client.deliver('token' => 'garbled_denied-1') }
    assert error.message.valid_encoding?
  end

  def test_NF_31_the_facade_does_not_raise_after_a_delivery_when_a_later_body_is_garbled
    setup_client
    fcm = legacy_for(@emulator)
    response = fcm.send_notification(%w[ok-1 garbled_notfound-2])
    assert_equal [nil, 'NotRegistered'], response[:response]['results'].map { |entry| entry['error'] }
    assert_equal 2, @emulator.send_requests.size
  end

  def test_NF_31_invalid_utf8_from_the_token_endpoint_is_an_authentication_error
    setup_client
    [[403, "{\"error\":\"denied \xff\"}"], [500, "\xff\xfe"], [200, "{\"x\":\"\xff\"}"]].each do |status, body|
      NotifyFcm::TokenCache.clear
      @emulator.script_token_replies([[status, {}, body.b]])
      error = assert_raises(NotifyFcm::AuthenticationError) { @client.deliver('token' => 'ok-1') }
      assert error.message.valid_encoding?
    end
  end

  def test_NF_31_text_with_invalid_bytes_is_repaired_without_scrub_and_valid_text_is_untouched
    assert_equal "ab�", NotifyFcm.utf8_text(BAD_UTF8)
    text = "café".dup
    assert_same text, NotifyFcm.utf8_text(text)
  end

  # --- S2: a stopped batch neither refreshes the token nor sends again ------------------------------------------

  def test_NF_52_a_401_arriving_after_the_batch_was_stopped_does_not_refresh_or_resend
    setup_client(concurrency: 1)
    @emulator.slow_seconds = 0.5
    assert_raises(Timeout::Error) { Timeout.timeout(0.2) { @client.deliver_all(%w[slow_unauthenticated-1 ok-2], MESSAGE) } }
    assert_equal 1, @emulator.token_requests.size
    assert_equal 1, @emulator.send_requests.size
    assert_empty worker_threads
  end

  # The caller's Timeout must fire on time even though the requests in flight would take much longer.
  def test_NF_52_an_interrupted_caller_does_not_wait_for_requests_in_flight
    setup_client(concurrency: 2)
    @emulator.slow_seconds = 4
    started = Time.now
    assert_raises(Timeout::Error) { Timeout.timeout(0.5) { @client.deliver_all(%w[slow-1 slow-2], MESSAGE) } }
    assert_operator Time.now - started, :<, 3
    assert_empty worker_threads
  end

  def test_NF_52_an_interrupted_facade_send_does_not_wait_for_requests_in_flight
    emulator = start_emulator(slow_seconds: 4)
    fcm = legacy_for(emulator)
    assert_equal 'success', fcm.send_notification(['ok-warm'])[:status] # the access token is cached
    started = Time.now
    assert_raises(Timeout::Error) { Timeout.timeout(0.5) { fcm.send_notification(%w[slow-1 slow-2]) } }
    assert_operator Time.now - started, :<, 3
    assert_empty worker_threads
  end

  # Waits until the emulator has seen +sends+ requests and the workers that stopped the run have exited, so that only
  # +remaining+ workers are alive.
  def wait_for_workers(emulator, sends, remaining)
    deadline = Time.now + 10
    Thread.pass until (emulator.send_requests.size >= sends && worker_threads.size <= remaining) || Time.now > deadline
  end

  def test_NF_52_a_batch_stopped_while_a_401_is_in_flight_does_not_refresh_or_resend
    setup_client(concurrency: 2, max_retries: 0)
    batch = nil
    runner = Thread.new { batch = @client.deliver_all(%w[gated_unauthenticated-1 unavailable-2], MESSAGE) }
    wait_for_workers(@emulator, 1, 1) # the unavailable-2 worker has stopped the run and exited
    @emulator.open_gate
    join_all([runner])
    assert_kind_of NotifyFcm::RequestError, batch.error # the first stop wins
    assert_equal 2, @emulator.send_requests.size, 'no resend after the refresh'
    assert_equal 1, @emulator.token_requests.size, 'no refresh'
  end

  def test_NF_52_a_batch_stopped_during_the_token_refresh_does_not_resend
    emulator = start_emulator
    real = NotifyFcm::TokenProvider::ServiceAccount.new(NotifyFcm::Credentials.load(emulator.account.to_h, emulator.token_uri),
                                                         cert_store: TestTls.cert_store, open_timeout: 2, read_timeout: 2)
    calls = 0
    provider = lambda do
      calls += 1
      if calls > 1 # the refresh is in progress: now the other worker may answer, stop the run and exit
        emulator.open_gate
        wait_for_workers(emulator, 2, 1)
      end
      real.access_token
    end
    client = NotifyFcm::Client.new(token_provider: provider, project_id: 'test-project', endpoint: emulator.url,
                                   ca_file: TestTls.ca_file, concurrency: 2, max_retries: 0)
    batch = client.deliver_all(%w[unauthenticated-1 gated_unavailable-2], MESSAGE)
    assert_kind_of NotifyFcm::RequestError, batch.error
    assert_equal 2, emulator.send_requests.size
    assert_equal 2, calls
  end

  def test_NF_52_a_stop_during_the_token_refresh_does_not_resend
    emulator = start_emulator
    real = NotifyFcm::TokenProvider::ServiceAccount.new(NotifyFcm::Credentials.load(emulator.account.to_h, emulator.token_uri),
                                                         cert_store: TestTls.cert_store, open_timeout: 2, read_timeout: 2)
    calls = 0
    provider = lambda do
      calls += 1
      sleep 0.5 if calls > 1
      real.access_token
    end
    client = provider_client(emulator, provider)
    assert_raises(Timeout::Error) { Timeout.timeout(0.2) { client.deliver_all(%w[unauthenticated-1], MESSAGE) } }
    sleep 1
    assert_equal 1, emulator.send_requests.size
    assert_empty worker_threads
  end

  # --- S3: a worker dying with a non-StandardError --------------------------------------------------------------

  def test_NF_52_a_fatal_worker_exception_is_raised_only_after_every_worker_has_exited
    emulator = start_emulator(slow_seconds: 0.5)
    real = NotifyFcm::TokenProvider::ServiceAccount.new(NotifyFcm::Credentials.load(emulator.account.to_h, emulator.token_uri),
                                                         cert_store: TestTls.cert_store, open_timeout: 2, read_timeout: 2)
    calls = 0
    provider = lambda do
      calls += 1
      raise NotImplementedError, 'no refresh' if calls > 1
      real.access_token
    end
    client = provider_client(emulator, provider)
    started = Time.now
    assert_raises(NotImplementedError) { client.deliver_all(%w[unauthenticated-1 slow-2 slow-3], MESSAGE) }
    assert_operator Time.now - started, :>=, 0.4
    assert_empty worker_threads
    assert_equal 3, emulator.send_requests.size
  end

  # --- N1: batch tokens are checked up front ---------------------------------------------------------------------

  def test_NF_52_an_invalid_utf8_token_raises_before_anything_is_sent
    setup_client
    assert_raises(ArgumentError) { @client.deliver_all(['ok-1', "ab\xff"], MESSAGE) }
    assert_empty @emulator.send_requests
    assert_empty @emulator.token_requests
  end

  def test_NF_52_tokens_in_other_encodings_are_normalised_to_utf8
    setup_client
    batch = @client.deliver_all(['ok-1'.encode(Encoding::UTF_16LE), 'ok-2'.b], MESSAGE)
    assert batch.success?
    assert_equal %w[ok-1 ok-2], @emulator.messages.map { |body| body['message']['token'] }.sort
  end

  def test_NF_82_the_facade_reports_an_invalid_utf8_token_as_invalid_registration_and_sends_the_others
    setup_client
    fcm = legacy_for(@emulator)
    response = fcm.send_notification(['ok-1', "ab\xff"])
    assert_equal [nil, 'InvalidRegistration'], response[:response]['results'].map { |entry| entry['error'] }
    assert_equal ['ok-1'], @emulator.messages.map { |body| body['message']['token'] }
  end

  # --- S5: workers actually started -----------------------------------------------------------------------------

  # Counts the calls of Client#work, one per worker thread that was started.
  def started_workers(tokens)
    calls = []
    trace = TracePoint.new(:call) { |point| calls << point.method_id if point.method_id == :work && point.path =~ /client\.rb/ }
    trace.enable
    begin
      @client.deliver_all(tokens, MESSAGE)
    ensure
      trace.disable
    end
    calls.size
  end

  def test_NF_52_only_min_of_concurrency_and_token_count_workers_are_started
    setup_client(concurrency: 8)
    assert_equal 2, started_workers(%w[ok-1 ok-2])
    assert_equal 8, started_workers(Array.new(20) { |index| "ok-#{index}" })
    setup_client(concurrency: 1)
    assert_equal 1, started_workers(%w[ok-1 ok-2])
  end
end

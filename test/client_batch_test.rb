# frozen_string_literal: true

require_relative 'test_helper'

class ClientBatchTest < NotifyFcmTest
  MESSAGE = { 'notification' => { 'title' => 'T', 'body' => 'B' } }.freeze

  def setup_client(overrides = {})
    @emulator = start_emulator
    @client = build_client(@emulator, overrides)
  end

  def sent_tokens
    @emulator.messages.map { |body| body['message']['token'] }
  end

  [1, 2, 8].each do |threads|
    define_method("test_NF_52_results_line_up_with_tokens_at_concurrency_#{threads}") do
      setup_client(concurrency: threads)
      tokens = %w[ok-1 unregistered-2 invalid_token-3 ok-4 sender_mismatch-5 ok-6 third_party-7]
      batch = @client.deliver_all(tokens, MESSAGE)
      assert batch.complete?
      refute batch.success?
      assert_equal tokens, batch.results.map(&:token)
      assert_equal [true, false, false, true, false, true, false], batch.results.map(&:success?)
      assert_equal %w[unregistered-2 invalid_token-3], batch.invalid_tokens
      assert_equal [3, 4], [batch.success_count, batch.failure_count]
      assert_empty batch.pending_tokens
      assert_equal tokens.sort, sent_tokens.sort
    end
  end

  def test_NF_52_the_access_token_is_fetched_once_for_all_workers
    setup_client(concurrency: 4)
    @client.deliver_all(Array.new(12) { |index| "ok-#{index}" }, MESSAGE)
    assert_equal 1, @emulator.token_requests.size
  end

  def test_NF_52_each_worker_keeps_its_connection_alive
    setup_client(concurrency: 3)
    batch = @client.deliver_all(Array.new(9) { |index| "ok-#{index}" }, MESSAGE)
    assert batch.success?
    assert_operator @emulator.send_requests.map(&:connection).uniq.size, :<=, 3
    assert_equal 9, @emulator.send_requests.size
  end

  def test_NF_61_retry_tokens_include_retryable_results_and_pending_tokens
    setup_client(concurrency: 1)
    batch = @client.deliver_all(%w[ok-1 unavailable-2 ok-3], MESSAGE)
    assert_equal ['ok-3'], batch.pending_tokens
    assert_equal %w[unavailable-2 ok-3], batch.retry_tokens
  end

  def test_NF_52_a_single_connection_serves_a_sequential_batch
    setup_client(concurrency: 1)
    @client.deliver_all(Array.new(5) { |index| "ok-#{index}" }, MESSAGE)
    assert_equal 1, @emulator.send_requests.map(&:connection).uniq.size
    assert_equal Array.new(5) { |index| "ok-#{index}" }, sent_tokens
  end

  def test_NF_52_an_empty_list_returns_an_empty_batch_without_any_request
    setup_client
    batch = @client.deliver_all([], MESSAGE)
    assert_equal [], batch.results
    assert batch.success?
    assert_empty @emulator.token_requests
  end

  def test_NF_52_arguments_are_validated
    setup_client
    ['ok-1', nil, { 'a' => 1 }, [nil], [''], [:sym], ['ok-1', 5]].each do |tokens|
      assert_raises(ArgumentError, tokens.inspect) { @client.deliver_all(tokens, MESSAGE) }
    end
    assert_raises(NotifyFcm::InvalidMessageError) { @client.deliver_all(['a'], MESSAGE.merge('token' => 'x')) }
    assert_raises(NotifyFcm::InvalidMessageError) { @client.deliver_all([], 'token' => 'x') }
    assert_empty @emulator.send_requests
  end

  def test_NF_52_validate_only_applies_to_every_request
    setup_client(validate_only: true)
    @client.deliver_all(%w[ok-1 ok-2], MESSAGE)
    assert_equal [true, true], @emulator.messages.map { |body| body['validate_only'] }
  end

  def test_NF_52_a_payload_error_stops_the_batch
    setup_client(concurrency: 1)
    tokens = %w[ok-1 payload_error-2 ok-3 ok-4]
    batch = @client.deliver_all(tokens, MESSAGE)
    refute batch.complete?
    assert_kind_of NotifyFcm::RequestError, batch.error
    assert_equal 'INVALID_ARGUMENT', batch.error.result.error_code
    assert_equal %w[ok-3 ok-4], batch.pending_tokens
    assert_equal 2, batch.results.compact.size
    assert_equal %w[ok-1 payload_error-2], sent_tokens
    assert_equal [1, 1], [batch.success_count, batch.failure_count]
  end

  def test_NF_52_an_invalid_token_does_not_stop_the_batch
    setup_client(concurrency: 1)
    batch = @client.deliver_all(%w[invalid_token-1 unregistered-2 ok-3], MESSAGE)
    assert batch.complete?
    assert_empty batch.pending_tokens
  end

  def test_NF_52_with_several_workers_the_failure_still_wins_and_nothing_is_lost
    setup_client(concurrency: 3)
    tokens = %w[payload_error-0] + Array.new(30) { |index| "gated_ok-#{index}" }
    batch = nil
    runner = Thread.new { batch = @client.deliver_all(tokens, MESSAGE) }
    # The other two workers are held inside the emulator until the worker with the failing token has stopped the run.
    wait_until { @emulator.send_requests.size >= 3 && worker_threads.size <= 2 }
    @emulator.open_gate
    join_all([runner])
    assert_kind_of NotifyFcm::RequestError, batch.error
    attempted = batch.results.compact.size
    assert_equal tokens.size - attempted, batch.pending_tokens.size
    assert_equal 3, attempted
  end

  def test_NF_52_quota_exceeded_is_a_request_level_failure
    setup_client(concurrency: 1)
    batch = @client.deliver_all(%w[ok-1 quota-2 ok-3], MESSAGE)
    assert_kind_of NotifyFcm::RequestError, batch.error
    assert_equal 'QUOTA_EXCEEDED', batch.error.result.error_code
    assert_equal ['ok-3'], batch.pending_tokens
  end

  def test_NF_52_a_server_error_left_after_retries_is_a_request_level_failure
    setup_client(concurrency: 1, max_retries: 1)
    batch = @client.deliver_all(%w[ok-1 internal-2 ok-3], MESSAGE)
    assert_equal 500, batch.error.result.status
    assert_equal ['ok-3'], batch.pending_tokens
  end

  def test_NF_53_retries_work_inside_a_batch
    setup_client(concurrency: 2)
    @emulator.script('ok-2', [:unavailable, :ok])
    batch = @client.deliver_all(%w[ok-1 ok-2 ok-3], MESSAGE)
    assert batch.success?
    assert_equal 4, @emulator.messages.size
  end

  def test_NF_54_a_rejected_token_is_refreshed_inside_a_batch
    setup_client(concurrency: 2)
    @emulator.script('ok-2', [:unauthenticated])
    batch = @client.deliver_all(%w[ok-1 ok-2 ok-3], MESSAGE)
    assert batch.success?
    assert_equal 2, @emulator.token_requests.size
  end

  def test_NF_54_permission_denied_is_an_authentication_error_on_the_batch
    setup_client(concurrency: 1)
    batch = @client.deliver_all(%w[ok-1 permission_denied-2 ok-3], MESSAGE)
    assert_kind_of NotifyFcm::AuthenticationError, batch.error
    assert_equal %w[permission_denied-2 ok-3], batch.pending_tokens
  end

  def test_NF_21_a_token_exchange_failure_is_reported_on_the_batch
    emulator = start_emulator
    wrong = TestServiceAccount.new(key: TestServiceAccount.other_key)
    client = NotifyFcm::Client.new(**client_options(emulator, credentials: wrong.to_h))
    batch = client.deliver_all(%w[ok-1 ok-2], MESSAGE)
    assert_kind_of NotifyFcm::AuthenticationError, batch.error
    assert_equal %w[ok-1 ok-2], batch.pending_tokens
    assert_empty emulator.send_requests
  end

  def test_NF_52_a_transport_failure_is_reported_on_the_batch
    setup_client(concurrency: 2, max_retries: 0)
    batch = @client.deliver_all(%w[hangup-1 hangup-2], MESSAGE)
    assert_kind_of NotifyFcm::TransportError, batch.error
    refute batch.complete?
  end

  def test_NF_52_unexpected_errors_from_the_token_provider_are_captured
    emulator = start_emulator
    client = NotifyFcm::Client.new(token_provider: lambda { raise IOError, 'vault down' }, project_id: 'test-project',
                                   endpoint: emulator.url, ca_file: TestTls.ca_file)
    batch = client.deliver_all(%w[ok-1], MESSAGE)
    assert_kind_of NotifyFcm::AuthenticationError, batch.error
    assert_kind_of IOError, batch.error.original
    assert_equal ['ok-1'], batch.pending_tokens
  end
end

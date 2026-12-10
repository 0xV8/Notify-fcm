# frozen_string_literal: true

require_relative 'test_helper'

class TokenProviderTest < NotifyFcmTest
  def provider(emulator, overrides = {})
    credentials = NotifyFcm::Credentials.load(emulator.account.to_h, emulator.token_uri)
    options = { cert_store: TestTls.cert_store, open_timeout: 2, read_timeout: 2 }.merge(overrides)
    NotifyFcm::TokenProvider::ServiceAccount.new(credentials, options)
  end

  def test_NF_21_exchange_posts_a_verified_jwt_as_a_form
    emulator = start_emulator
    token = provider(emulator).access_token
    assert_equal 'ya29.emulated-1', token
    request = emulator.token_requests.first
    assert_equal 'application/x-www-form-urlencoded', request.headers['content-type']
    assert_equal 'urn:ietf:params:oauth:grant-type:jwt-bearer', request.form['grant_type']
    assert_equal 3, request.form['assertion'].split('.').size
    assert_match(/\Agrant_type=urn:ietf:params:oauth:grant-type:jwt-bearer&assertion=[\w.-]+\z/, request.body)
  end

  def test_NF_22_tokens_are_cached_across_providers
    emulator = start_emulator
    assert_equal provider(emulator).access_token, provider(emulator).access_token
    assert_equal 1, emulator.token_requests.size
  end

  def test_NF_22_invalidate_forces_a_new_exchange
    emulator = start_emulator
    subject = provider(emulator)
    first = subject.access_token
    subject.invalidate(first)
    refute_equal first, subject.access_token
    assert_equal 2, emulator.token_requests.size
  end

  def test_NF_22_expired_tokens_are_exchanged_again
    emulator = start_emulator(expires_in: 1)
    subject = provider(emulator)
    first = subject.access_token
    sleep 1.1
    refute_equal first, subject.access_token
  end

  def test_NF_22_concurrent_misses_may_exchange_twice_but_always_succeed
    emulator = start_emulator
    subject = provider(emulator)
    tokens = values_of(Array.new(4) { Thread.new { subject.access_token } })
    assert tokens.all? { |token| token.start_with?('ya29.') }
    assert_operator emulator.token_requests.size, :<=, 4
  end

  def test_NF_21_google_error_text_is_reported_without_secrets
    emulator = start_emulator
    wrong = TestServiceAccount.new(key: TestServiceAccount.other_key)
    credentials = NotifyFcm::Credentials.load(wrong.to_h, emulator.token_uri)
    subject = NotifyFcm::TokenProvider::ServiceAccount.new(credentials, cert_store: TestTls.cert_store, open_timeout: 2, read_timeout: 2)
    error = assert_raises(NotifyFcm::AuthenticationError) { subject.access_token }
    assert_includes error.message, 'invalid_grant: Invalid JWT Signature.'
    assertion = emulator.token_requests.first.form['assertion']
    refute_includes error.message, assertion
    refute_includes error.message, 'PRIVATE KEY'
  end

  def test_NF_21_unusable_replies_become_authentication_errors
    emulator = start_emulator
    emulator.script_token_replies([[500, {}, '<html>oops</html>'],
                                   [200, {}, '{"expires_in":5}'],
                                   [200, {}, '{"access_token":"","expires_in":5}'],
                                   [200, {}, '{"error":5,"error_description":""}'],
                                   [302, {}, '']])
    subject = provider(emulator)
    assert_match(/failed: HTTP 500\z/, assert_raises(NotifyFcm::AuthenticationError) { subject.access_token }.message)
    3.times { assert_match(/failed: HTTP 200\z/, assert_raises(NotifyFcm::AuthenticationError) { subject.access_token }.message) }
    assert_match(/failed: HTTP 302\z/, assert_raises(NotifyFcm::AuthenticationError) { subject.access_token }.message)
  end

  def test_NF_21_default_lifetime_applies_when_expires_in_is_missing_or_invalid
    emulator = start_emulator
    emulator.script_token_replies([[200, {}, '{"access_token":"a1"}'], [200, {}, '{"access_token":"a2","expires_in":"x"}'],
                                   [200, {}, '{"access_token":"a3","expires_in":-5}']])
    subject = provider(emulator)
    assert_equal 'a1', subject.access_token
    NotifyFcm::TokenCache.clear
    assert_equal 'a2', subject.access_token
    NotifyFcm::TokenCache.clear
    assert_equal 'a3', subject.access_token
    assert_equal 'a3', subject.access_token
  end

  def test_transport_failures_propagate_as_transport_errors
    emulator = start_emulator
    emulator.script_token_replies([:hangup])
    assert_raises(NotifyFcm::TransportError) { provider(emulator).access_token }
  end

  def test_label_and_client_email
    subject = provider(start_emulator)
    assert_equal account.client_email, subject.client_email
    assert_equal "client_email=#{account.client_email}", subject.label
  end

  def test_NF_23_callable_provider
    calls = 0
    callable = NotifyFcm::TokenProvider::Callable.new(lambda { calls += 1; "tok-#{calls}" })
    assert_equal 'tok-1', callable.access_token
    assert_equal 'tok-2', callable.access_token
    assert_nil callable.invalidate('tok-2')
    assert_nil callable.client_email
    assert_match(/\Atoken_provider=/, callable.label)
  end

  def test_NF_23_an_exception_from_the_callable_becomes_an_authentication_error_with_fixed_text
    secret = 'SECRET-from-the-vault'
    callable = NotifyFcm::TokenProvider::Callable.new(lambda { raise IOError, secret })
    error = assert_raises(NotifyFcm::AuthenticationError) { callable.access_token }
    assert_equal 'token_provider raised IOError', error.message
    assert_kind_of IOError, error.original
    refute_includes error.message, secret
    assert_nil error.cause if error.respond_to?(:cause)
  end

  def test_NF_23_callable_must_return_a_non_empty_string
    [nil, '', 5, :sym].each do |value|
      callable = NotifyFcm::TokenProvider::Callable.new(lambda { value })
      assert_raises(NotifyFcm::AuthenticationError) { callable.access_token }
    end
  end

  def test_NF_31_a_lone_surrogate_escape_from_the_token_endpoint_is_replaced
    emulator = start_emulator
    server = start_server { |_request| [400, { 'Content-Type' => 'application/json' }, '{"error":"invalid_grant","error_description":"\\udc80 no"}'] }
    credentials = NotifyFcm::Credentials.load(emulator.account.to_h, server.url)
    subject = NotifyFcm::TokenProvider::ServiceAccount.new(credentials, cert_store: TestTls.cert_store, open_timeout: 2, read_timeout: 2)
    error = assert_raises(NotifyFcm::AuthenticationError) { subject.access_token }
    assert error.message.valid_encoding?
  end
end

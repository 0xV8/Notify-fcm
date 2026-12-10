# frozen_string_literal: true

require_relative 'test_helper'
class CredentialsTest < NotifyFcmTest
  SECRET = 'SECRET-MARKER-do-not-leak'

  def load(source, override = nil)
    NotifyFcm::Credentials.load(source, override)
  end

  def assert_no_cause(error)
    assert_nil error.cause if error.respond_to?(:cause)
  end

  def test_NF_10_hash_with_string_keys
    creds = load(account.to_h)
    assert_equal account.client_email, creds.client_email
    assert_equal 'key-id-1', creds.private_key_id
    assert_equal 'test-project', creds.project_id
    assert_equal NotifyFcm::TOKEN_URI, creds.token_uri
  end

  def test_NF_10_hash_with_symbol_keys
    symbols = {}
    account.to_h.each { |name, value| symbols[name.to_sym] = value }
    assert_equal account.client_email, load(symbols).client_email
  end

  def test_NF_10_json_text_with_leading_space
    assert_equal account.client_email, load("  \n#{account.to_json}").client_email
  end

  def test_NF_10_a_file_path_with_surrounding_whitespace_is_found
    with_tempfile(account.to_json) { |path| assert_equal account.client_email, load("#{path}\n").client_email }
  end

  def test_NF_10_file_path
    with_tempfile(account.to_json) { |path| assert_equal account.client_email, load(path).client_email }
  end

  def test_NF_10_io_like_object
    assert_equal account.client_email, load(StringIO.new(account.to_json)).client_email
  end

  def test_NF_10_environment_file
    with_tempfile(account.to_json) do |path|
      with_env('GOOGLE_APPLICATION_CREDENTIALS', path) do
        assert_equal account.client_email, load(nil).client_email
      end
    end
  end

  def test_NF_10_environment_unset_or_empty_or_not_a_file
    with_env('GOOGLE_APPLICATION_CREDENTIALS', nil) { assert_raises(NotifyFcm::ConfigurationError) { load(nil) } }
    with_env('GOOGLE_APPLICATION_CREDENTIALS', '') { assert_raises(NotifyFcm::ConfigurationError) { load(nil) } }
    with_env('GOOGLE_APPLICATION_CREDENTIALS', '/nonexistent/sa.json') do
      error = assert_raises(NotifyFcm::ConfigurationError) { load(nil) }
      assert_match(/GOOGLE_APPLICATION_CREDENTIALS/, error.message)
    end
  end

  def test_NF_10_unsupported_source_types
    assert_raises(NotifyFcm::ConfigurationError) { load(42) }
    assert_raises(NotifyFcm::ConfigurationError) { load(['a']) }
  end

  def test_NF_10_not_json_inputs
    assert_raises(NotifyFcm::ConfigurationError) { load('{not json') }
    assert_raises(NotifyFcm::ConfigurationError) { load(StringIO.new('[1,2]')) }
    assert_raises(NotifyFcm::ConfigurationError) { load(StringIO.new('')) }
  end

  def test_NF_10_unusable_strings_are_configuration_errors_that_do_not_echo_the_string
    ['/nonexistent/file.json', "bad\0path", "\xff\xfe broken", 'just words'].each do |text|
      error = assert_raises(NotifyFcm::ConfigurationError) { load(text) }
      refute_kind_of NotifyFcm::LegacyApiKeyError, error
      refute_includes error.message, text
    end
  end

  def test_NF_11_pkcs1_pem_is_accepted
    pkcs1 = account.key.to_pem
    assert_includes pkcs1, 'BEGIN RSA PRIVATE KEY'
    assert_equal account.client_email, load(account.to_h('private_key' => pkcs1)).client_email
  end

  def test_NF_11_private_key_id_and_project_are_optional
    creds = load(account.to_h('private_key_id' => nil, 'project_id' => nil))
    assert_nil creds.private_key_id
    assert_nil creds.project_id
  end

  def test_NF_11_required_fields
    assert_raises(NotifyFcm::ConfigurationError) { load(account.to_h('type' => 'authorized_user')) }
    assert_raises(NotifyFcm::ConfigurationError) { load(account.to_h('type' => nil)) }
    assert_raises(NotifyFcm::ConfigurationError) { load(account.to_h('client_email' => nil)) }
    assert_raises(NotifyFcm::ConfigurationError) { load(account.to_h('client_email' => '')) }
    assert_raises(NotifyFcm::ConfigurationError) { load(account.to_h('private_key' => nil)) }
    assert_raises(NotifyFcm::ConfigurationError) { load(account.to_h('private_key' => 12)) }
  end

  def test_NF_13_invalid_private_key_does_not_leak_or_chain
    error = assert_raises(NotifyFcm::ConfigurationError) do
      load(account.to_h('private_key' => "-----BEGIN PRIVATE KEY-----\n#{SECRET}\n-----END PRIVATE KEY-----\n"))
    end
    refute_includes error.message, SECRET
    assert_no_cause(error)
  end

  def test_NF_13_public_key_only_is_rejected
    error = assert_raises(NotifyFcm::ConfigurationError) do
      load(account.to_h('private_key' => account.key.public_key.to_pem))
    end
    assert_match(/private_key/, error.message)
  end

  def test_NF_13_invalid_json_does_not_leak_or_chain
    error = assert_raises(NotifyFcm::ConfigurationError) { load("{\"private_key\": \"#{SECRET}\" oops") }
    refute_includes error.message, SECRET
    assert_no_cause(error)
  end

  def test_NF_13_inspect_hides_the_key
    text = load(account.to_h).inspect
    refute_includes text, 'PRIVATE KEY'
    assert_includes text, account.client_email
  end

  def test_NF_13_wrong_type_messages_do_not_contain_the_key
    error = assert_raises(NotifyFcm::ConfigurationError) { load(account.to_h('type' => 'x')) }
    refute_includes error.message, 'PRIVATE KEY'
  end

  def test_NF_12_legacy_server_keys_raise_with_migration_help
    legacy = ['AAAAabc1234:' + 'x' * 140, 'AIza' + 'a' * 35]
    legacy.each do |key|
      error = assert_raises(NotifyFcm::LegacyApiKeyError) { load(key) }
      assert_includes error.message, 'June 2024'
      assert_includes error.message, 'https://firebase.google.com/docs/cloud-messaging/migrate-v1'
      assert_includes error.message, 'Generate new private key'
      refute_includes error.message, key
    end
  end

  def test_NF_12_every_aaaa_shape_and_the_aiza_shape_is_recognised
    shapes = ['AAAAabc1234:APA91bHun4MxP5egoKMwt2KZFBaFUH-1RYqx', 'AAAA1234567:short', 'AAAAx:y', 'AAAAab_-12:APA91b_-z',
              'AIza' + 'Sy-_' * 8 + 'abc']
    shapes.each { |key| assert_raises(NotifyFcm::LegacyApiKeyError, key) { load(key) } }
    ['AAAA:x', 'AAAAabc', 'BBBBabc1234:x', 'AIza-short', 'key=AAAAabc1234:x'].each do |text|
      assert_raises(NotifyFcm::ConfigurationError, text) { load(text) }
    end
  end

  def test_NF_12_the_message_names_both_routes_and_does_not_echo_the_key
    key = 'AAAAabc1234:' + 'x' * 140
    error = assert_raises(NotifyFcm::LegacyApiKeyError) { load(key) }
    assert_includes error.message, 'service-account JSON'
    assert_includes error.message, 'GOOGLE_APPLICATION_CREDENTIALS'
    assert_includes error.message, 'NOTIFY_FCM'
    refute_includes error.message, key
  end

  def test_NF_80_account_input_tells_service_accounts_from_everything_else
    assert NotifyFcm::Credentials.account_input?(account.to_h)
    assert NotifyFcm::Credentials.account_input?(" \n#{account.to_json}")
    assert NotifyFcm::Credentials.account_input?(StringIO.new(account.to_json))
    with_tempfile(account.to_json) { |path| assert NotifyFcm::Credentials.account_input?("#{path}\n") }
    [nil, 'API-KEY', 'AAAAabc1234:xyz', '/nonexistent/file.json', "bad\0path", "\xff".dup.force_encoding('UTF-8'), 5, :sym].each do |source|
      refute NotifyFcm::Credentials.account_input?(source), source.inspect
    end
  end

  def test_NF_12_surrounding_whitespace_does_not_hide_a_legacy_key
    key = 'AAAAabc1234:' + 'x' * 140
    ["#{key}\n", "  #{key}\r\n", "\n#{'AIza' + 'a' * 35} "].each do |text|
      assert_raises(NotifyFcm::LegacyApiKeyError) { load(text) }
    end
  end

  def test_NF_10_strings_in_other_encodings_are_configuration_errors_that_do_not_echo_the_input
    json = account.to_json
    inputs = [json.encode('UTF-16LE'), json.encode('UTF-16BE'), "AIza#{'a' * 35}".encode('UTF-16LE'),
              "caf\xE9".dup.force_encoding('ISO-8859-1'), 'plain'.encode('UTF-32LE')]
    inputs.each do |text|
      error = assert_raises(NotifyFcm::ConfigurationError, text.encoding.to_s) { load(text) }
      refute_kind_of NotifyFcm::LegacyApiKeyError, error
      refute_includes error.message, 'AIza'
    end
  end

  def test_NF_14_token_uri_defaults_and_allow_list
    assert_equal 'https://oauth2.googleapis.com/token', load(account.to_h).token_uri
    NotifyFcm::GOOGLE_TOKEN_URIS.each do |uri|
      assert_equal uri, load(account.to_h('token_uri' => uri)).token_uri
    end
  end

  def test_NF_14_foreign_token_uri_is_refused
    error = assert_raises(NotifyFcm::ConfigurationError) do
      load(account.to_h('token_uri' => 'https://attacker.example/token'))
    end
    refute_includes error.message, 'attacker'
  end

  def test_NF_14_override_wins_even_over_a_foreign_credentials_uri
    creds = load(account.to_h('token_uri' => 'https://attacker.example/token'), 'https://127.0.0.1:9/token')
    assert_equal 'https://127.0.0.1:9/token', creds.token_uri
  end

  def test_sign_produces_a_verifiable_rs256_signature
    creds = load(account.to_h)
    signature = creds.sign('data')
    assert account.key.public_key.verify(OpenSSL::Digest.new('SHA256'), signature, 'data')
  end
end

# frozen_string_literal: true

require_relative 'test_helper'

# One regression test per finding of docs/research/2026-12-09-audit.md.
class AuditRegressionTest < NotifyFcmTest
  ROOT = File.expand_path('..', __dir__)

  def lib_files
    Dir[File.join(ROOT, 'lib', '**', '*.rb')]
  end

  def lib_source
    lib_files.map { |file| File.read(file) }.join("\n")
  end

  def legacy_client(emulator, options = {})
    fcm = nil
    capture_stderr do
      fcm = NOTIFY_FCM.new(emulator.account.to_h,
                           { endpoint: emulator.url, token_uri: emulator.token_uri, ca_file: TestTls.ca_file }.merge(options))
    end
    fcm.body = 'B'
    fcm
  end

  def test_NF_A1_requests_go_to_the_v1_api_with_a_bearer_token_not_the_legacy_endpoint
    emulator = start_emulator
    build_client(emulator).deliver('token' => 'ok-1')
    request = emulator.send_requests.first
    assert_equal '/v1/projects/test-project/messages:send', request.path
    assert_match(/\ABearer /, request.headers['authorization'])
    refute_includes request.headers['authorization'], 'key='
    refute_includes lib_source, '/fcm/send'
    assert_equal 'https://fcm.googleapis.com', NotifyFcm::FCM_ENDPOINT
  end

  def test_NF_A2_no_runtime_dependencies_and_no_httparty
    spec = Gem::Specification.load(File.join(ROOT, 'notify_fcm.gemspec'))
    assert_empty spec.runtime_dependencies
    refute_includes lib_source, 'httparty'
    refute(($LOADED_FEATURES).any? { |feature| feature.include?('httparty') })
    required = lib_source.scan(/^\s*require\s+'([^']+)'/).flatten.uniq.sort
    assert_equal %w[json net/http openssl thread time timeout uri zlib], required
  end

  def test_NF_A3_caller_options_cannot_replace_headers_or_disable_tls_verification
    emulator = start_emulator
    fcm = nil
    output = capture_stderr do
      fcm = NOTIFY_FCM.new(emulator.account.to_h, endpoint: emulator.url, token_uri: emulator.token_uri,
                                                  ca_file: TestTls.ca_file, headers: { 'X-Extra' => '1' }, verify: false)
    end
    assert_includes output, 'headers, verify'
    fcm.body = 'B'
    assert_equal 1, fcm.send_notification(['ok-1'])[:response]['success']
    request = emulator.send_requests.first
    assert_match(/\ABearer /, request.headers['authorization'])
    assert_equal 'application/json; charset=UTF-8', request.headers['content-type']
    refute request.headers.key?('x-extra')
    untrusted = nil
    capture_stderr { untrusted = NOTIFY_FCM.new(emulator.account.to_h, endpoint: emulator.url, token_uri: emulator.token_uri, verify: false) }
    untrusted.body = 'B'
    assert_raises(OpenSSL::SSL::SSLError) { untrusted.send_notification(['ok-1']) }
  end

  def test_NF_A4_secrets_are_not_in_inspect_output
    emulator = start_emulator
    client = build_client(emulator)
    client.deliver('token' => 'ok-1')
    legacy = legacy_client(emulator)
    credentials = NotifyFcm::Credentials.load(account.to_h)
    provider = NotifyFcm::TokenProvider::ServiceAccount.new(credentials, {})
    secrets = [account.private_key_pem.lines[1].strip, 'PRIVATE KEY', emulator.issued_tokens.first]
    [client, legacy, credentials, provider.label, NotifyFcm::TokenProvider::Callable.new(lambda { 'x' }).label].each do |object|
      text = object.inspect
      secrets.each { |secret| refute_includes text, secret }
    end
    refute_includes client.instance_variables.map(&:to_s).join, 'api_key'
  end

  def test_NF_A4_secrets_are_not_in_error_messages_or_causes
    emulator = start_emulator
    wrong = TestServiceAccount.new(key: TestServiceAccount.other_key)
    client = NotifyFcm::Client.new(**client_options(emulator, credentials: wrong.to_h))
    error = assert_raises(NotifyFcm::AuthenticationError) { client.deliver('token' => 'ok-1') }
    assertion = emulator.token_requests.first.form['assertion']
    texts = [error.message]
    texts << error.cause.to_s if error.respond_to?(:cause)
    texts.each do |text|
      refute_includes text, assertion
      refute_includes text, 'PRIVATE KEY'
    end
  end

  def test_NF_A5_a_stalled_server_cannot_hang_a_worker
    emulator = start_emulator(slow_seconds: 1.0)
    client = build_client(emulator, read_timeout: 0.2, max_retries: 0)
    started = Time.now
    assert_raises(NotifyFcm::TransportError) { client.deliver('token' => 'slow-1') }
    assert_operator Time.now - started, :<, 0.9
    defaults = NotifyFcm::Client.instance_method(:initialize).parameters.map(&:last)
    assert_includes defaults, :open_timeout
    assert_includes defaults, :read_timeout
    assert_includes defaults, :write_timeout
  end

  def test_NF_A6_package_metadata_points_at_the_real_repository_over_https
    spec = Gem::Specification.load(File.join(ROOT, 'notify_fcm.gemspec'))
    uris = [spec.homepage, spec.metadata['source_code_uri'], spec.metadata['changelog_uri'], spec.metadata['bug_tracker_uri']]
    uris.each do |uri|
      assert_match(%r{\Ahttps://github\.com/0xV8/Notify-fcm}, uri)
    end
    assert_equal 'true', spec.metadata['rubygems_mfa_required']
    refute_includes File.read(File.join(ROOT, 'notify_fcm.gemspec')), 'vipin08'
  end

  def test_NF_A7_the_gemspec_is_in_the_repository_and_describes_a_buildable_gem
    spec = Gem::Specification.load(File.join(ROOT, 'notify_fcm.gemspec'))
    assert_equal NotifyFcm::VERSION, spec.version.to_s
    assert_equal '>= 2.0', spec.required_ruby_version.to_s
    spec.files.each { |file| assert File.file?(File.join(ROOT, file)), file }
    assert_includes spec.files, 'lib/notify_fcm.rb'
    assert_includes spec.files, 'LICENSE'
    assert_equal 'MIT', spec.license
  end

  def test_NF_A8_send_with_a_symbol_is_object_send_again
    emulator = start_emulator
    fcm = legacy_client(emulator)
    fcm.title = 'Title'
    assert_equal 'Title', fcm.send(:title)
    assert_empty emulator.messages
  end

  def test_NF_A9_unexpected_statuses_are_never_swallowed_as_an_empty_result
    emulator = start_emulator(project_id: 'other')
    result = build_client(emulator, project_id: 'wrong').deliver('token' => 'ok-1')
    refute result.success?
    assert_equal 404, result.status
    assert_equal 'NOT_FOUND', result.error_code
    assert_equal 'HTTP_302', build_client(emulator, project_id: 'other', max_retries: 0).deliver('token' => 'redirect-1').error_code
    fcm = legacy_client(emulator, project_id: 'wrong')
    refute_equal({}, fcm.send_notification(['ok-1']))
    assert_equal 'InvalidParameters', fcm.send_notification(['ok-1'])[:response]['results'].first['error']
  end

  def test_NF_A9_a_non_json_success_body_does_not_raise
    emulator = start_emulator
    assert build_client(emulator).deliver('token' => 'non_json-1').success?
  end

  def test_NF_A10_payload_fields_are_mapped_to_the_places_fcm_reads_them_from
    emulator = start_emulator
    fcm = legacy_client(emulator)
    fcm.vibrate = false
    fcm.priority = 'high'
    fcm.send_notification(['ok-1'])
    sent = emulator.messages.first['message']
    refute sent['notification'].key?('priority')
    refute sent['notification'].key?('vibrate')
    refute_includes JSON.generate(sent), 'null'
    assert_equal false, sent['android']['notification']['default_vibrate_timings']
    assert_equal 'HIGH', sent['android']['priority']
    assert_equal 'ok-1', sent['token']
  end

  def test_NF_A10_a_string_token_and_the_options_argument_work
    emulator = start_emulator
    fcm = legacy_client(emulator)
    assert_equal 1, fcm.send_notification('ok-1', { ignored: true })[:response]['success']
  end

  def test_NF_A11_each_target_gets_its_own_v1_message
    emulator = start_emulator
    build_client(emulator).deliver_all(%w[ok-1 ok-2 ok-3], 'notification' => { 'title' => 'T' })
    messages = emulator.messages.map { |body| body['message'] }
    assert_equal %w[ok-1 ok-2 ok-3], messages.map { |message| message['token'] }.sort
    messages.each { |message| refute message.key?('registration_ids') }
  end

  def test_NF_A12_no_removed_or_unused_stdlib_is_required
    source = lib_source
    refute_match(/require\s+'cgi'/, source)
    refute_match(/require\s+'(?:base64|logger|ostruct|set)'/, source)
    refute_match(/CGI\./, source)
  end

  def test_NF_A13_readme_states_the_supported_rubies_and_the_real_license_file
    readme = File.read(File.join(ROOT, 'README.md'))
    refute_includes readme, 'LICENSE.txt'
    assert_match(/2\.0/, readme)
    assert_match(/4\.0/, readme)
    assert File.file?(File.join(ROOT, 'LICENSE'))
  end
end

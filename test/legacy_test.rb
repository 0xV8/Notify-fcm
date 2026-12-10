# frozen_string_literal: true

require_relative 'test_helper'

class LegacyTest < NotifyFcmTest
  def setup_legacy(options = {})
    @emulator = start_emulator(retry_after: '31')
    @fcm = legacy_for(@emulator, { concurrency: 1 }.merge(options))
  end

  def legacy_for(emulator, options = {})
    defaults = { endpoint: emulator.url, token_uri: emulator.token_uri, ca_file: TestTls.ca_file }
    capture_stderr { @built = NOTIFY_FCM.new(emulator.account.to_h, defaults.merge(options)) }
    @built
  end

  def sent_message(index = 0)
    @emulator.messages[index]['message']
  end

  # --- construction and deprecation -----------------------------------------------------------------------------

  def test_NF_88_the_first_instance_prints_the_deprecation_once
    emulator = start_emulator
    output = with_deprecation_warnings(true) do
      capture_stderr { 2.times { NOTIFY_FCM.new(emulator.account.to_h, endpoint: emulator.url, ca_file: TestTls.ca_file) } }
    end
    assert_equal 1, output.scan('[notify_fcm] DEPRECATION: NOTIFY_FCM is deprecated; use NotifyFcm::Client (see README). It will be removed in 3.0.').size
  end

  def test_NF_80_a_legacy_server_key_does_not_raise_and_sends_fail_without_network_traffic
    ['AAAAabc1234:' + 'x' * 140, 'AIza' + 'c' * 35].each do |key|
      fcm = nil
      with_env('GOOGLE_APPLICATION_CREDENTIALS', nil) do
        output = capture_stderr { fcm = NOTIFY_FCM.new(key, endpoint: 'https://127.0.0.1:1') }
        refute_includes output, key
      end
      fcm.body = 'B'
      assert_equal({ status: 'failed', response: 'Authentication Error!' }, fcm.send_notification(['ok-1']))
    end
  end

  def test_NF_80_credentials_may_be_json_text_or_a_file
    emulator = start_emulator
    capture_stderr do
      NOTIFY_FCM.new(emulator.account.to_json, endpoint: emulator.url)
      with_tempfile(emulator.account.to_json) { |path| NOTIFY_FCM.new(path, endpoint: emulator.url) }
    end
  end

  def test_NF_80_options_are_honoured_with_string_or_symbol_keys
    emulator = start_emulator(project_id: 'custom-project')
    fcm = legacy_for(emulator, 'project_id' => 'custom-project', 'concurrency' => 2, 'timeout' => 3)
    fcm.body = 'B'
    assert_equal 1, fcm.send_notification('ok-1')[:response]['success']
    assert_includes fcm.inspect, 'project_id=custom-project'
  end

  def test_NF_80_unsupported_options_are_ignored_with_one_warning_naming_them
    emulator = start_emulator
    output = capture_stderr do
      NOTIFY_FCM.new(emulator.account.to_h, headers: { 'X' => '1' }, 'verify' => false, format: :json,
                                             endpoint: emulator.url, token_uri: emulator.token_uri,
                                             ca_file: TestTls.ca_file)
    end
    warning = output.lines.grep(/NOTICE: NOTIFY_FCM ignores these options/)
    assert_equal 1, warning.size
    assert_includes warning.first, 'headers, verify, format'
    refute_includes warning.first, 'endpoint'
  end

  def test_NF_80_timeout_applies_and_transport_errors_re_raise_the_original_exception
    emulator = start_emulator(slow_seconds: 1.0)
    fcm = legacy_for(emulator, timeout: 0.2)
    fcm.body = 'B'
    started = Time.now
    error = assert_raises(Net::ReadTimeout, Timeout::Error) { fcm.send_notification('slow-1') }
    assert_kind_of Timeout::Error, error
    assert_operator Time.now - started, :<, 15
  end

  # --- accessors and validation ---------------------------------------------------------------------------------

  def test_NF_81_accessors
    setup_legacy
    %w[body title icon sound vibrate color priority image data click_action].each do |name|
      @fcm.public_send("#{name}=", name)
      assert_equal name, @fcm.public_send(name)
    end
  end

  def test_NF_82_argument_checks
    setup_legacy
    error = assert_raises(ArgumentError) { @fcm.send_notification(['ok-1']) }
    assert_equal 'Body is missing', error.message
    @fcm.body = 'B'
    assert_equal 'DeviceToken not Found', assert_raises(ArgumentError) { @fcm.send_notification([]) }.message
    assert_equal 'DeviceToken not Found', assert_raises(ArgumentError) { @fcm.send_notification(nil) }.message
    assert_empty @emulator.messages
  end

  def test_NF_82_a_string_is_one_token_and_the_options_argument_is_accepted
    setup_legacy
    @fcm.body = 'B'
    response = @fcm.send_notification('ok-1', { anything: true })
    assert_equal 1, response[:response]['success']
    assert_equal 'ok-1', sent_message['token']
  end

  # --- payload mapping ------------------------------------------------------------------------------------------

  def test_NF_83_defaults_send_only_what_is_set
    setup_legacy
    @fcm.body = 'B'
    @fcm.send_notification(['ok-1'])
    assert_equal({ 'token' => 'ok-1', 'notification' => { 'body' => 'B' },
                   'android' => { 'notification' => { 'default_vibrate_timings' => true } } }, sent_message)
  end

  def test_NF_83_full_mapping
    setup_legacy
    @fcm.title = 'T'
    @fcm.body = 'B'
    @fcm.image = 'https://x/y.png'
    @fcm.icon = 'ic'
    @fcm.color = '#000000'
    @fcm.sound = 'default'
    @fcm.click_action = 'OPEN'
    @fcm.vibrate = false
    @fcm.priority = 'high'
    @fcm.data = { 'a' => 'b', 'n' => 5, 'h' => { 'x' => 1 }, 'l' => [1, 2], 'nil' => nil, sym: :v }
    @fcm.send_notification(['ok-1'])
    assert_equal({ 'title' => 'T', 'body' => 'B', 'image' => 'https://x/y.png' }, sent_message['notification'])
    assert_equal({ 'priority' => 'HIGH',
                   'notification' => { 'icon' => 'ic', 'color' => '#000000', 'sound' => 'default',
                                       'click_action' => 'OPEN', 'default_vibrate_timings' => false } },
                 sent_message['android'])
    assert_equal({ 'headers' => { 'apns-priority' => '10' },
                   'payload' => { 'aps' => { 'sound' => 'default', 'category' => 'OPEN' } } }, sent_message['apns'])
    assert_equal({ 'a' => 'b', 'n' => '5', 'h' => '{"x":1}', 'l' => '[1,2]', 'sym' => 'v' }, sent_message['data'])
  end

  def test_NF_83_priority_spellings
    setup_legacy
    @fcm.body = 'B'
    { 'high' => %w[HIGH 10], :high => %w[HIGH 10], 10 => %w[HIGH 10], '10' => %w[HIGH 10], 'HIGH' => %w[HIGH 10],
      'normal' => %w[NORMAL 5], :normal => %w[NORMAL 5], 5 => %w[NORMAL 5], '5' => %w[NORMAL 5] }.each do |value, expected|
      @fcm.priority = value
      @fcm.send_notification(['ok-1'])
      sent = @emulator.messages.last['message']
      assert_equal expected, [sent['android']['priority'], sent['apns']['headers']['apns-priority']], value.inspect
    end
  end

  def test_NF_83_priority_nil_omits_both_and_other_values_are_ignored_with_one_notice
    setup_legacy
    @fcm.body = 'B'
    @fcm.send_notification(['ok-1'])
    refute sent_message.key?('apns')
    refute sent_message['android'].key?('priority')
    output = capture_stderr do
      ['urgent', 7, :low, ''].each do |value|
        @fcm.priority = value
        assert_equal 'success', @fcm.send_notification(['ok-1'])[:status], value.inspect
        refute sent_message.key?('apns')
        refute sent_message['android'].key?('priority')
      end
    end
    assert_equal 1, output.scan('NOTICE: NOTIFY_FCM ignores a priority').size
  end

  def test_NF_83_data_must_be_a_hash
    setup_legacy
    @fcm.body = 'B'
    @fcm.data = 'string'
    assert_raises(ArgumentError) { @fcm.send_notification(['ok-1']) }
  end

  # --- results ---------------------------------------------------------------------------------------------------

  def test_NF_84_the_one_x_shape_with_per_token_errors
    setup_legacy
    @fcm.body = 'B'
    tokens = %w[ok-1 unregistered-2 invalid_token-3 sender_mismatch-4 third_party-5 ok-6]
    response = @fcm.send_notification(tokens)
    assert_equal :success, response[:status].to_sym
    body = response[:response]
    assert_kind_of Integer, body['multicast_id']
    assert_operator body['multicast_id'], :>, 0
    assert_operator body['multicast_id'], :<, 2**63
    assert_equal [2, 4, 0], [body['success'], body['failure'], body['canonical_ids']]
    errors = body['results'].map { |entry| entry['error'] }
    assert_equal [nil, 'NotRegistered', 'InvalidRegistration', 'MismatchSenderId', 'InvalidApnsCredential', nil], errors
    assert_match(%r{\A0:}, body['results'][0]['message_id'])
    assert_equal 'success', response[:status]
  end

  def test_NF_84_a_payload_error_is_never_reported_as_a_token_error
    setup_legacy
    @fcm.body = 'B'
    assert_equal 'Json Fields are invalid', @fcm.send_notification(['payload_error-1'])[:response]
  end

  def test_NF_84_other_error_codes_are_invalid_parameters
    emulator = start_emulator(project_id: 'x')
    other = legacy_for(emulator, project_id: 'missing')
    other.body = 'B'
    assert_equal 'InvalidParameters', other.send_notification(['ok-1'])[:response]['results'].first['error']
  end

  def test_NF_85_request_level_outcomes
    setup_legacy
    @fcm.body = 'B'
    assert_equal({ status: 'failed', response: 'Json Fields are invalid' }, @fcm.send_notification(['payload_error-1']))
    assert_equal 'Authentication Error!', @fcm.send_notification(['permission_denied-1'])[:response]
    assert_equal 'Server is temporarily unavailable.', @fcm.send_notification(['quota-1'])[:response]
    assert_equal 'Server is temporarily unavailable.', @fcm.send_notification(['unavailable-1'])[:response]
    assert_equal 'FCM internal server error!', @fcm.send_notification(['internal-1'])[:response]
  end

  def test_NF_85_authentication_failures
    emulator = start_emulator
    wrong = TestServiceAccount.new(key: TestServiceAccount.other_key)
    capture_stderr do
      fcm = NOTIFY_FCM.new(wrong.to_h, endpoint: emulator.url, token_uri: emulator.token_uri, ca_file: TestTls.ca_file)
      fcm.body = 'B'
      assert_equal({ status: 'failed', response: 'Authentication Error!' }, fcm.send_notification(['ok-1']))
    end
  end

  def test_NF_85_wrong_project_credentials_are_a_failure_with_one_warning_even_with_stale_tokens
    setup_legacy
    @fcm.body = 'B'
    response = nil
    output = capture_stderr do
      response = @fcm.send_notification(%w[sender_mismatch-1 sender_mismatch-2 sender_mismatch-3 invalid_token-4])
    end
    assert_equal 'failed', response[:status]
    assert_match(/\AMismatchSenderId: the service account does not belong/, response[:response])
    assert_equal 1, output.scan('MismatchSenderId').size
  end

  def test_NF_85_a_single_sender_mismatch_is_also_a_failure
    setup_legacy
    @fcm.body = 'B'
    response = nil
    capture_stderr { response = @fcm.send_notification(['sender_mismatch-1']) }
    assert_equal 'failed', response[:status]
    assert_match(/MismatchSenderId/, response[:response])
  end

  def test_NF_85_a_mismatch_next_to_a_delivery_stays_a_per_token_error
    setup_legacy
    @fcm.body = 'B'
    response = @fcm.send_notification(%w[sender_mismatch-1 ok-2])
    assert_equal 'success', response[:status]
    assert_equal 'MismatchSenderId', response[:response]['results'].first['error']
    other = @fcm.send_notification(%w[sender_mismatch-1 payload_error-2])
    assert_equal 'Json Fields are invalid', other[:response]
  end

  def test_NF_84_a_batch_stopped_after_a_delivery_reports_per_token_outcomes
    setup_legacy
    @fcm.body = 'B'
    response = @fcm.send_notification(%w[ok-1 unavailable-2 ok-3])
    assert_equal 'success', response[:status]
    assert_equal [1, 2], [response[:response]['success'], response[:response]['failure']]
    errors = response[:response]['results'].map { |entry| entry['error'] }
    assert_equal [nil, 'Unavailable', 'Unavailable'], errors
    assert_equal 2, @emulator.messages.size
  end

  def test_NF_84_internal_errors_map_to_internal_server_error
    setup_legacy
    @fcm.body = 'B'
    response = @fcm.send_notification(%w[ok-1 internal-2])
    assert_equal [nil, 'InternalServerError'], response[:response]['results'].map { |entry| entry['error'] }
  end

  def test_NF_84_a_payload_error_after_a_delivery_is_not_an_invalid_token
    setup_legacy
    @fcm.body = 'B'
    response = @fcm.send_notification(%w[ok-1 payload_error-2 ok-3])
    assert_equal [nil, 'InvalidParameters', 'Unavailable'], response[:response]['results'].map { |entry| entry['error'] }
  end

  def test_NF_60_a_payload_error_quoting_the_token_text_is_json_fields_are_invalid
    setup_legacy
    @fcm.body = 'B'
    response = @fcm.send_notification(%w[quoting_payload-1 quoting_payload-2 quoting_payload-3 quoting_payload-4])
    assert_equal({ status: 'failed', response: 'Json Fields are invalid' }, response)
    assert_equal 1, @emulator.messages.size
  end

  def test_NF_24_a_token_endpoint_returning_a_header_injection_is_an_authentication_error
    setup_legacy
    @fcm.body = 'B'
    @emulator.script_token_replies([[200, {}, JSON.generate('access_token' => "bad\ntoken", 'expires_in' => 3600)]])
    assert_equal({ status: 'failed', response: 'Authentication Error!' }, @fcm.send_notification(['ok-1']))
    assert_empty @emulator.send_requests
  end

  def test_NF_32_a_cut_off_success_is_reported_as_a_delivery
    setup_legacy
    @fcm.body = 'B'
    response = @fcm.send_notification(['truncated-1'])
    assert_equal 'success', response[:status]
    assert_equal [{ 'message_id' => nil }], response[:response]['results']
    assert_equal 1, @emulator.messages.size
  end

  # --- send / deliver ----------------------------------------------------------------------------------------------

  def test_NF_86_deliver_is_the_new_name
    setup_legacy
    @fcm.body = 'B'
    assert_equal 1, @fcm.deliver(['ok-1'], {})[:response]['success']
    assert_equal 1, @fcm.deliver('ok-2')[:response]['success']
  end

  def test_NF_86_send_with_an_array_still_sends_and_warns_once
    setup_legacy
    @fcm.body = 'B'
    output = with_deprecation_warnings(true) { capture_stderr { 2.times { assert_equal 'success', @fcm.send(['ok-1'])[:status] } } }
    assert_equal 1, output.scan('DEPRECATION: NOTIFY_FCM#send(tokens) is deprecated; use #deliver(tokens)').size
    assert_equal 2, @emulator.messages.size
  end

  def test_NF_86_send_with_anything_else_is_object_send
    setup_legacy
    @fcm.title = 'hello'
    assert_equal 'hello', @fcm.send(:title)
    @fcm.send(:body=, 'changed')
    assert_equal 'changed', @fcm.body
    assert_equal 'changed', @fcm.send(:body) { :ignored }
    assert_equal 'x', @fcm.send(:instance_eval) { 'x' }
    assert_raises(NoMethodError) { @fcm.send(:no_such_method) }
    assert_equal 'hello', @fcm.public_send(:title)
    assert_empty @emulator.messages
  end

  def test_NF_84_data_that_cannot_be_serialised_is_the_1x_json_fields_answer
    setup_legacy
    @fcm.body = 'B'
    @fcm.data = { 'nested' => { 'x' => Float::NAN } }
    assert_equal({ status: 'failed', response: 'Json Fields are invalid' }, @fcm.send_notification(['ok-1']))
    assert_empty @emulator.messages
  end

  def test_NF_86_keywords_pass_through_send
    setup_legacy
    def @fcm.keyword_target(first, k: 0)
      [first, k]
    end
    assert_equal [:a, 1], @fcm.send(:keyword_target, :a, k: 1)
    assert_equal [:a, 0], @fcm.send(:keyword_target, :a)
  end

  # --- inspect ----------------------------------------------------------------------------------------------------

  def test_NF_87_inspect_has_no_secrets
    setup_legacy
    assert_equal "#<NOTIFY_FCM project_id=test-project client_email=#{account.client_email}>", @fcm.inspect
    refute_includes @fcm.inspect, 'PRIVATE KEY'
  end

  def test_NF_87_the_1x_public_methods_are_restored
    setup_legacy
    %w[build_body message_body response_builder parse_response].each do |name|
      assert @fcm.respond_to?(name), name
    end
  end
end

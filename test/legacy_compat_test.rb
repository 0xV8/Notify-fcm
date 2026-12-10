# frozen_string_literal: true

require_relative 'test_helper'
require 'open3'
require 'stringio'

# CC-60 / CC-61: code written for notify_fcm 1.x keeps running. The 1.x README example runs verbatim against the
# emulator, configured only through GOOGLE_APPLICATION_CREDENTIALS and NOTIFY_FCM.default_options. One test per row
# of docs/research/2026-12-09-compatibility-audit.md follows.
class LegacyCompatTest < NotifyFcmTest
  include LegacyFacadeSetup

  # --- CC-61: the 1.x README example, verbatim ------------------------------------------------------------------

  def test_CC_61_the_1x_readme_example_runs_unchanged_and_returns_the_1x_shape
    response = nil
    output = capture_stderr do
      fcm = NOTIFY_FCM.new("API-KEY")

      device_token= ["xxxxxxxx", "xxxxxxx"] # an array of one or more client device tokens

      fcm.title="My Title"                  # Set Title

      fcm.body ="My Body"                   # Set Body

      fcm.color = "#000000"                 # Set Colour Code

      fcm.sound = "default"                 # Set your Notification sound

      response = fcm.send(device_token)     # Send Notification
    end
    assert_equal :success, response[:status].to_sym
    body = response[:response]
    assert_kind_of Integer, body['multicast_id']
    assert_equal [2, 0, 0], [body['success'], body['failure'], body['canonical_ids']]
    assert_equal 2, body['results'].size
    assert(body['results'].all? { |entry| entry['message_id'] =~ /\A0:\d+\z/ })
    assert_equal %w[xxxxxxxx xxxxxxx], @emulator.messages.map { |sent| sent['message']['token'] }
    assert_equal({ 'title' => 'My Title', 'body' => 'My Body' }, sent['notification'])
    assert_equal({ 'color' => '#000000', 'sound' => 'default', 'default_vibrate_timings' => true },
                 sent['android']['notification'])
    assert_equal 'default', sent['apns']['payload']['aps']['sound']
    assert_includes output, "NOTICE: NOTIFY_FCM uses the service account #{@emulator.account.client_email}"
    refute_includes output, 'API-KEY'
    refute_includes output, 'PRIVATE KEY'
  end

  # --- the audit rows ------------------------------------------------------------------------------------------------

  def test_CC_60_row_new_never_raises_and_a_missing_key_is_reported_at_send
    ['API-KEY', 'AAAAabc1234:' + 'x' * 140, 'AIza' + 'c' * 35, nil, '', 5].each do |key|
      with_env('GOOGLE_APPLICATION_CREDENTIALS', nil) do
        fcm = legacy(key)
        assert_includes @output, 'NOTICE: NOTIFY_FCM was not given a service account'
        if key.nil?
          assert_equal 'Api Key not Found', assert_raises(ArgumentError) { fcm.send_notification(['ok-1']) }.message
        else
          assert_equal({ status: 'failed', response: 'Authentication Error!' }, fcm.send_notification(['ok-1']))
        end
        NotifyFcm::Deprecation.reset!
      end
    end
    assert_empty @emulator.send_requests
    assert_empty @emulator.token_requests
  end

  def test_NF_87_inspect_without_credentials_and_with_the_environment_account_has_no_secrets
    with_env('GOOGLE_APPLICATION_CREDENTIALS', nil) { assert_equal '#<NOTIFY_FCM without credentials>', legacy('API-KEY').inspect }
    inspected = legacy('API-KEY').inspect
    assert_equal "#<NOTIFY_FCM project_id=test-project client_email=#{@emulator.account.client_email}>", inspected
    refute_includes inspected, 'PRIVATE KEY'
  end

  def test_NF_80_the_environment_route_is_used_for_nil_and_any_string_with_one_notice_per_process
    fcm = legacy(nil)
    assert_includes @output, @emulator.account.client_email
    assert_equal 1, fcm.send_notification(['ok-1'])[:response]['success']
    assert_equal '', capture_stderr { legacy('API-KEY') }
    assert_equal 1, fcm.inspect.scan(@emulator.account.client_email).size
  end

  def test_NF_80_an_environment_file_that_is_unusable_is_the_same_as_none
    [nil, '', '/nonexistent/file.json', 'not even a path'].each do |value|
      with_env('GOOGLE_APPLICATION_CREDENTIALS', value) do
        NotifyFcm::Deprecation.reset!
        fcm = legacy('API-KEY')
        assert_equal 'failed', fcm.send_notification(['ok-1'])[:status]
      end
    end
    with_tempfile(@emulator.account.to_json.sub('service_account', 'authorized_user')) do |path|
      with_env('GOOGLE_APPLICATION_CREDENTIALS', path) { assert_equal 'failed', legacy('API-KEY').send_notification(['ok-1'])[:status] }
    end
    [['project_id', nil], ['project_id', 'My Project']].each do |name, value|
      data = JSON.parse(@emulator.account.to_json)
      value.nil? ? data.delete(name) : data[name] = value
      with_tempfile(JSON.generate(data)) do |path|
        with_env('GOOGLE_APPLICATION_CREDENTIALS', path) do
          NotifyFcm::Deprecation.reset!
          fcm = nil
          output = capture_stderr { fcm = NOTIFY_FCM.new('API-KEY') } # never raises
          assert_includes output, 'Google removed the legacy FCM API'
          assert_equal 'failed', fcm.tap { |instance| instance.body = 'B' }.send_notification(['ok-1'])[:status]
        end
      end
    end
    with_tempfile('{"type":"service_account"}') do |path|
      with_env('GOOGLE_APPLICATION_CREDENTIALS', path) { assert_equal 'failed', legacy('API-KEY').send_notification(['ok-1'])[:status] }
    end
    assert_empty @emulator.send_requests
  end

  def test_NF_80_an_environment_file_without_a_project_id_is_usable_with_the_project_id_option
    data = JSON.parse(@emulator.account.to_json)
    data.delete('project_id')
    with_tempfile(JSON.generate(data)) do |path|
      with_env('GOOGLE_APPLICATION_CREDENTIALS', path) do
        given = legacy('API-KEY', project_id: @emulator.project_id)
        assert_equal 'success', given.send_notification(['ok-1'])[:status]
      end
    end
  end

  def test_NF_80_a_malformed_service_account_still_fails_fast
    assert_raises(NotifyFcm::ConfigurationError) { legacy(@emulator.account.to_h('private_key' => 'nope')) }
    assert_raises(NotifyFcm::ConfigurationError) { legacy('{"type":') }
    assert_raises(NotifyFcm::ConfigurationError) { legacy(StringIO.new('{}')) }
  end

  def test_CC_60_row_one_bad_element_does_not_stop_the_others
    fcm = legacy('API-KEY')
    response = fcm.send_notification(['ok-1', nil, '', 5, "ab\xff", 'ok-2'])
    assert_equal 'success', response[:status]
    results = response[:response]['results']
    assert_equal [nil, 'InvalidRegistration', 'InvalidRegistration', 'InvalidRegistration', 'InvalidRegistration', nil],
                 results.map { |entry| entry['error'] }
    assert_equal [2, 4], [response[:response]['success'], response[:response]['failure']]
    assert_equal %w[ok-1 ok-2], @emulator.messages.map { |sent| sent['message']['token'] }
    assert_equal({ 'success' => 0, 'failure' => 1 }, fcm.send_notification([nil])[:response].select { |name, _| %w[success failure].include?(name) })
  end

  def test_CC_60_row_any_priority_and_any_color_are_accepted
    fcm = legacy('API-KEY')
    fcm.priority = 'urgent'
    fcm.color = 'red'
    output = capture_stderr { assert_equal 'success', fcm.send_notification('ok-1')[:status] }
    assert_includes output, 'NOTICE: NOTIFY_FCM ignores a priority'
    assert_includes output, 'NOTICE: NOTIFY_FCM ignores a color'
    refute sent['android']['notification'].key?('color')
    refute sent['android'].key?('priority')
    refute sent.key?('apns')
    fcm.color = '#A1b2C3'
    fcm.priority = :high
    fcm.send_notification('ok-1')
    assert_equal '#A1b2C3', sent(1)['android']['notification']['color']
    assert_equal 'HIGH', sent(1)['android']['priority']
  end

  def test_CC_60_row_subclasses_can_override_build_body_and_message_body
    subclass = Class.new(NOTIFY_FCM) do
      def message_body
        { notification: { 'title' => 'Sub', 'body' => body, 'icon' => 'i', 'vibrate' => false, 'click_action' => 'OPEN' },
          'data' => { 'k' => 5, :s => { 'x' => 1 } } }
      end

      def build_body(registration_ids, options = {})
        super.merge(time_to_live: '60', collapse_key: 'news', content_available: true, mutable_content: 1,
                    restricted_package_name: 'com.example', priority: 'high', other: 1)
      end
    end
    fcm = nil
    @output = capture_stderr { fcm = subclass.new('API-KEY') }
    fcm.body = 'Body'
    before = Time.now.to_i
    output = capture_stderr { assert_equal 'success', fcm.send_notification(%w[ok-1 ok-2])[:status] }
    assert_includes output, 'NOTICE: NOTIFY_FCM ignores these request fields: other'
    assert_equal %w[ok-1 ok-2], @emulator.messages.map { |sent| sent['message']['token'] }
    assert_equal({ 'title' => 'Sub', 'body' => 'Body' }, sent['notification'])
    assert_equal({ 'k' => '5', 's' => '{"x":1}' }, sent['data'])
    android = sent['android']
    assert_equal %w[HIGH 60s news com.example], [android['priority'], android['ttl'], android['collapse_key'], android['restricted_package_name']]
    assert_equal({ 'icon' => 'i', 'click_action' => 'OPEN', 'default_vibrate_timings' => false }, android['notification'])
    headers = sent['apns']['headers']
    assert_equal %w[10 news], [headers['apns-priority'], headers['apns-collapse-id']]
    assert_operator headers['apns-expiration'].to_i, :>=, before + 60
    assert_equal({ 'category' => 'OPEN', 'content-available' => 1, 'mutable-content' => 1 }, sent['apns']['payload']['aps'])
  end

  def test_CC_60_row_build_body_may_change_the_token_list_and_use_to_or_string_keys
    changed = Class.new(NOTIFY_FCM) do
      def build_body(ids, options = {})
        { 'registration_ids' => ids.reject { |id| id == 'skip' }, 'notification' => { 'body' => 'S' }, 'time_to_live' => 'soon' }
      end
    end
    fcm = nil
    capture_stderr { fcm = changed.new('API-KEY') }
    fcm.body = 'B'
    output = capture_stderr { fcm.send_notification(%w[ok-1 skip ok-2]) }
    assert_includes output, 'time_to_live'
    assert_equal %w[ok-1 ok-2], @emulator.messages.map { |sent| sent['message']['token'] }
    assert_equal({ 'body' => 'S' }, sent['notification'])
    single = Class.new(NOTIFY_FCM) do
      def build_body(_ids, _options = {})
        { to: 'ok-3', notification: { body: 'T' } }
      end
    end
    capture_stderr { single.new('API-KEY').tap { |instance| instance.body = 'B' }.send_notification('ignored') }
    assert_equal 'ok-3', sent(2)['token']
    nothing = Class.new(NOTIFY_FCM) do
      def build_body(_ids, _options = {})
        {}
      end
    end
    capture_stderr { nothing.new('API-KEY').tap { |instance| instance.body = 'B' }.send_notification('ok-4') }
    assert_equal 'ok-4', sent(3)['token'] # without ids in the body, the tokens that were given are used
  end

  def test_CC_60_row_response_builder_and_parse_response_see_a_response_like_httpartys
    seen = []
    watcher = Class.new(NOTIFY_FCM) do
      define_method(:response_builder) do |response|
        seen << [response.code, response.body, response.headers, response.success?, response.parsed_response, response.to_s]
        super(response)
      end
    end
    fcm = nil
    capture_stderr { fcm = watcher.new('API-KEY') }
    fcm.body = 'B'
    result = fcm.send_notification('ok-1')
    code, body, headers, success, parsed, text = seen.first
    assert_equal [200, true, {}], [code, success, headers]
    assert_equal result[:response], parsed
    assert_equal body, text
    assert_equal result[:response], JSON.parse(body)
    failing = NOTIFY_FCM::Response.new(401, '')
    assert_equal [false, nil], [failing.success?, failing.parsed_response]
  end

  def test_CC_60_row_the_1x_methods_work_when_called_directly
    fcm = legacy('API-KEY')
    assert_equal({ registration_ids: ['t'], extra: 1 }, fcm.build_body(['t'], extra: 1))
    assert_equal({ registration_ids: ['t'] }, fcm.build_body(['t']))
    fcm.title = 'T'
    assert_equal({ notification: { body: 'B', title: 'T', icon: nil, sound: nil, vibrate: true, color: nil, priority: nil } }, fcm.message_body)
    fcm.image = 'i'
    fcm.click_action = 'c'
    fcm.data = { 'a' => 'b' }
    assert_equal({ notification: { body: 'B', title: 'T', icon: nil, sound: nil, vibrate: true, color: nil, priority: nil,
                                   image: 'i', click_action: 'c' }, data: { 'a' => 'b' } }, fcm.message_body)
    parse = lambda { |code, body| fcm.parse_response(NOTIFY_FCM::Response.new(code, body)) }
    assert_equal({ status: 'success', response: { 'a' => 1 } }, parse.call(200, '{"a":1}'))
    assert_equal({ status: 'success', response: {} }, parse.call(200, ''))
    assert_equal 'Json Fields are invalid', parse.call(400, '')[:response]
    assert_equal 'Authentication Error!', parse.call(401, '')[:response]
    assert_equal 'Server is temporarily unavailable.', parse.call(503, '')[:response]
    assert_equal 'FCM internal server error!', parse.call(500, '')[:response]
    assert_equal({}, parse.call(404, ''))
    assert_equal({ status: 'success', response: {} }, fcm.response_builder(Struct.new(:code, :body).new(200, nil)))
  end

  def test_CC_60_row_timeouts_proxy_and_ca_options_from_1x_are_honoured
    proxy = start_proxy
    fcm = legacy('API-KEY', http_proxyaddr: '127.0.0.1', http_proxyport: proxy.port, http_proxyuser: 'us er',
                            http_proxypass: 'p:w', timeout: 5, read_timeout: 9)
    assert_equal 1, fcm.send_notification('ok-1')[:response]['success']
    assert_equal "Basic #{['us er:p:w'].pack('m0')}", proxy.requests.first.headers['proxy-authorization']
    options = fcm.instance_variable_get(:@notify_fcm_client).instance_variable_get(:@connection_options)
    assert_equal [5, 9, 5], [options[:open_timeout], options[:read_timeout], options[:write_timeout]]
    no_user = legacy('API-KEY', http_proxyaddr: '127.0.0.1', http_proxyport: proxy.port)
    assert_equal 1, no_user.send_notification('ok-2')[:response]['success']
    assert_nil proxy.requests.last.headers['proxy-authorization']
    ssl = legacy('API-KEY', ssl_ca_file: TestTls.ca_file, ca_file: nil, ssl_ca_path: TestTls.ca_path)
    assert_equal 1, ssl.send_notification('ok-3')[:response]['success']
  end

  # SF-2: a 1.x subclass may define a class method called configure (one idiom yields self, the other takes settings);
  # the class-level methods of the facade must neither call it nor be broken by it.
  def connection_options_of(fcm)
    fcm.instance_variable_get(:@notify_fcm_client).instance_variable_get(:@connection_options)
  end

  def test_CC_60_a_subclass_class_method_called_configure_does_not_interfere_with_the_class_level_settings
    proxy = start_proxy
    yielding = Class.new(NOTIFY_FCM) do
      def self.configure
        yield self
      end
    end
    taking = Class.new(NOTIFY_FCM) do
      def self.configure(settings = {})
        settings
      end
    end
    [yielding, taking].each do |subclass|
      subclass.default_timeout 5
      subclass.http_proxy '127.0.0.1', proxy.port, 'user', 'pass'
      subclass.default_options.merge!(NOTIFY_FCM.default_options.reject { |name, _| name == :http_proxyaddr })
      fcm = nil
      capture_stderr { fcm = subclass.new('API-KEY') }
      fcm.body = 'B'
      assert_equal 5, connection_options_of(fcm)[:read_timeout]
      assert_equal 1, fcm.send_notification('ok-1')[:response]['success']
      refute_nil connection_options_of(fcm)[:proxy], 'the proxy setting reached the client'
    end
    refute_empty proxy.requests, 'the sends went through the proxy'
  end

  # NF-80: HTTParty applied a timeout only when it was an Integer or a Float; anything else was ignored.
  def test_NF_80_a_timeout_that_is_not_an_integer_or_a_float_is_ignored_with_one_notice
    emulator = start_emulator
    options = { endpoint: emulator.url, token_uri: emulator.token_uri, ca_file: TestTls.ca_file }
    fcm = nil
    output = capture_stderr do
      fcm = NOTIFY_FCM.new(emulator.account.to_h, options.merge(timeout: '5', read_timeout: Rational(1, 2)))
      NOTIFY_FCM.new(emulator.account.to_h, options.merge(open_timeout: '9'))
    end
    assert_equal 1, output.scan('ignores a timeout option').size
    fcm.body = 'B'
    assert_equal 1, fcm.send_notification('ok-1')[:response]['success']
    assert_equal 60, connection_options_of(fcm)[:read_timeout]
    assert_equal 60, connection_options_of(fcm)[:open_timeout]
  end

  def test_NF_80_a_class_level_timeout_that_is_a_string_is_ignored
    emulator = start_emulator
    subclass = Class.new(NOTIFY_FCM) { default_timeout '5' }
    fcm = nil
    output = capture_stderr do
      fcm = subclass.new(emulator.account.to_h, endpoint: emulator.url, token_uri: emulator.token_uri,
                                                 ca_file: TestTls.ca_file)
    end
    assert_includes output, 'ignores a timeout option'
    assert_equal [60, 60, 60], connection_options_of(fcm).values_at(:open_timeout, :read_timeout, :write_timeout)
    fcm.body = 'B'
    assert_equal 1, fcm.send_notification('ok-1')[:response]['success']
  end

  def test_NF_80_integer_and_float_timeouts_above_zero_apply_and_others_are_ignored
    emulator = start_emulator
    options = { endpoint: emulator.url, token_uri: emulator.token_uri, ca_file: TestTls.ca_file }
    fcm = nil
    capture_stderr { fcm = NOTIFY_FCM.new(emulator.account.to_h, options.merge(timeout: 7, open_timeout: 2.5)) }
    assert_equal 7, connection_options_of(fcm)[:read_timeout]
    assert_equal 2.5, connection_options_of(fcm)[:open_timeout]
    capture_stderr do
      fcm = NOTIFY_FCM.new(emulator.account.to_h, options.merge(open_timeout: 0, write_timeout: -1, read_timeout: 0.0))
    end
    assert_equal [60, 60, 60], connection_options_of(fcm).values_at(:open_timeout, :read_timeout, :write_timeout)
    fcm.body = 'B'
    assert_equal 1, fcm.send_notification('ok-1')[:response]['success']
  end

  # SF-B (NF-89): HTTParty's inheritance rule. A subclass starts with a copy of its parent's options; each read merges
  # the parent's current options under its own and keeps the result.
  def test_NF_89_settings_a_parent_gains_later_reach_its_subclasses_on_their_next_read
    NOTIFY_FCM.default_options.clear
    child = Class.new(NOTIFY_FCM)
    grandchild = Class.new(child)
    NOTIFY_FCM.default_timeout 7
    child.http_proxy 'proxy.example', 3128
    assert_equal({ timeout: 7 }, NOTIFY_FCM.default_options)
    assert_equal({ timeout: 7, http_proxyaddr: 'proxy.example', http_proxyport: 3128, http_proxyuser: nil,
                   http_proxypass: nil }, child.default_options)
    assert_equal child.default_options, grandchild.default_options
    later = Class.new(child)
    assert_equal child.default_options, later.default_options
    assert_equal({ timeout: 7 }, NOTIFY_FCM.default_options, 'a child setting never reaches its parent')
  end

  def test_NF_89_default_options_can_be_assigned_and_a_subclass_gets_a_deep_copy_of_what_it_merges
    callback = proc { :callback }
    assigned = { list: [1, [2]], callback: callback, nested: { 'k' => 'v' } }
    NOTIFY_FCM.default_options = assigned
    assert_same assigned, NOTIFY_FCM.default_options, 'the reader returns the Hash that was assigned'
    child = Class.new(NOTIFY_FCM)
    view = child.default_options
    assert_equal [1, [2]], view[:list]
    refute_same NOTIFY_FCM.default_options[:list], view[:list]
    refute_same NOTIFY_FCM.default_options[:nested], view[:nested]
    refute_same callback, view[:callback]
    assert_equal :callback, view[:callback].call
    view[:list][1] << 3
    assert_equal [1, [2]], NOTIFY_FCM.default_options[:list], 'the parent is not changed through the copy'
  end

  # HTTParty's setters write through the reader, so a subclass setter stores the parent's current options first.
  def test_NF_89_a_subclass_setter_merges_the_parents_current_options_into_the_subclass_before_setting_its_key
    NOTIFY_FCM.default_options.clear
    child = Class.new(NOTIFY_FCM)
    NOTIFY_FCM.default_timeout 5
    child.http_proxy 'p', 1
    NOTIFY_FCM.default_timeout 9
    assert_equal 5, child.default_options[:timeout]
    assert_equal 9, NOTIFY_FCM.default_options[:timeout]
  end

  def test_NF_89_a_late_setting_on_an_intermediate_class_reaches_its_descendants_and_not_the_root
    NOTIFY_FCM.default_options.clear
    middle = Class.new(NOTIFY_FCM)
    leaf = Class.new(middle)
    middle.read_timeout 3
    assert_equal({ read_timeout: 3 }, leaf.default_options)
    assert_equal({}, NOTIFY_FCM.default_options)
  end

  def test_NF_89_a_key_a_subclass_already_holds_keeps_its_value_when_the_parent_changes_it
    NOTIFY_FCM.default_options.clear
    NOTIFY_FCM.default_timeout 7
    child = Class.new(NOTIFY_FCM)
    child.open_timeout 2
    assert_equal({ timeout: 7, open_timeout: 2 }, child.default_options)
    NOTIFY_FCM.default_timeout 9
    NOTIFY_FCM.open_timeout 8
    assert_equal({ timeout: 7, open_timeout: 2 }, child.default_options, 'merged in earlier or set by the child: kept')
    assert_equal 9, NOTIFY_FCM.default_options[:timeout]
    fresh = Class.new(NOTIFY_FCM)
    assert_equal({ timeout: 9, open_timeout: 8 }, fresh.default_options)
    # The copy is taken when the subclass is created: a parent change before the subclass's first read does not win.
    early = Class.new(NOTIFY_FCM)
    NOTIFY_FCM.default_timeout 5
    assert_equal 9, early.default_options[:timeout]
  end

  def test_NF_89_a_late_parent_setting_reaches_the_client_of_a_subclass_including_the_proxy
    proxy = start_proxy
    child = Class.new(NOTIFY_FCM)
    NOTIFY_FCM.default_timeout 7
    NOTIFY_FCM.read_timeout 11
    NOTIFY_FCM.http_proxy '127.0.0.1', proxy.port
    fcm = nil
    capture_stderr { fcm = child.new('API-KEY') }
    fcm.body = 'B'
    assert_equal [7, 11, 7], [connection_options_of(fcm)[:open_timeout], connection_options_of(fcm)[:read_timeout],
                              connection_options_of(fcm)[:write_timeout]]
    assert_equal 1, fcm.send_notification('ok-1')[:response]['success']
    refute_empty proxy.requests, 'the send went through the proxy of the parent'
  end

  def test_NF_89_concurrent_reads_and_writes_on_several_classes_finish
    NOTIFY_FCM.default_options.clear
    middle = Class.new(NOTIFY_FCM)
    leaf = Class.new(middle)
    threads = [NOTIFY_FCM, middle, leaf].each_with_index.map do |klass, index|
      Thread.new do
        200.times do |count|
          klass.default_timeout(count) if count % 3 == index
          leaf.default_options
          middle.default_options
        end
      end
    end
    join_all(threads)
    assert_kind_of Hash, leaf.default_options
  end

  SINGLETON_ALLOW_LIST = %i[default_options default_options= default_timeout open_timeout read_timeout write_timeout http_proxy ssl_ca_file
                            ssl_ca_path inherited].freeze

  def test_CC_60_every_class_level_method_the_facade_adds_carries_the_prefix_apart_from_the_1x_and_httparty_names
    names = NOTIFY_FCM.singleton_methods(false) + NOTIFY_FCM.singleton_class.private_instance_methods(false)
    allowed = SINGLETON_ALLOW_LIST + NOTIFY_FCM.const_get(:IGNORED_CLASS_METHODS).map(&:to_sym)
    unprefixed = names.reject { |name| name.to_s.start_with?('notify_fcm_') } - allowed
    assert_empty unprefixed
  end

  # NF-80 item 3: a constructed instance without a usable account looks again for GOOGLE_APPLICATION_CREDENTIALS at each
  # send, and starts sending (with the notice of that route) as soon as the variable names a usable file.
  def test_NF_80_an_instance_without_an_account_starts_sending_when_a_file_appears
    with_env('GOOGLE_APPLICATION_CREDENTIALS', nil) do
      fcm = legacy('AAAAexample:legacy-server-key')
      2.times { assert_equal({ status: 'failed', response: 'Authentication Error!' }, fcm.send_notification(%w[ok-1])) }
      assert_empty @emulator.messages
      output = capture_stderr do
        with_env('GOOGLE_APPLICATION_CREDENTIALS', @credentials.path) do
          assert_equal 'success', fcm.send_notification(%w[ok-1])[:status]
        end
      end
      assert_includes output, 'uses the service account'
    end
  end

  def test_CC_60_row_the_defaults_are_1x_defaults_without_retries_and_without_output
    fcm = legacy('API-KEY')
    options = fcm.instance_variable_get(:@notify_fcm_client).instance_variable_get(:@connection_options)
    assert_equal [60, 60, 60], [options[:open_timeout], options[:read_timeout], options[:write_timeout]]
    assert_equal 0, fcm.instance_variable_get(:@notify_fcm_client).instance_variable_get(:@policy).instance_variable_get(:@max_retries)
    @emulator.script('unavailable-1', [:unavailable, :ok])
    assert_equal 'Server is temporarily unavailable.', fcm.send_notification('unavailable-1')[:response]
    assert_equal 1, @emulator.messages.size, 'no retry'
    assert_equal '', capture_stderr { with_deprecation_warnings(false) { NOTIFY_FCM.new(@emulator.account.to_h, default_options_only) } }
  end

  def default_options_only
    {}
  end

  def test_CC_60_row_multicast_id_is_an_integer_and_every_error_has_a_1x_name
    fcm = legacy('API-KEY')
    response = fcm.send_notification(%w[ok-1 unregistered-2 invalid_token-3 sender_mismatch-4 third_party-5 third_party_denied-6])
    assert_equal [nil, 'NotRegistered', 'InvalidRegistration', 'MismatchSenderId', 'InvalidApnsCredential', 'InvalidApnsCredential'],
                 response[:response]['results'].map { |entry| entry['error'] }
    assert_operator response[:response]['multicast_id'], :>, 0
    assert_operator response[:response]['multicast_id'], :<, 2**63
    # Each of these stops a real batch (retryable or a request-level failure), so it follows a delivery.
    { 'quota-2' => 'DeviceMessageRateExceeded', 'payload_error-2' => 'InvalidParameters', 'internal-2' => 'InternalServerError',
      'unspecified-2' => 'InternalServerError', 'html-2' => 'InternalServerError', 'redirect-2' => 'InvalidParameters',
      'unavailable-2' => 'Unavailable' }.each do |token, expected|
      results = fcm.send_notification(['ok-1', token])[:response]['results']
      assert_equal [nil, expected], results.map { |entry| entry['error'] }, token
    end
  end

  def test_CC_60_row_credentials_of_another_project_do_not_make_callers_prune_tokens
    other = start_emulator(account: TestServiceAccount.new)
    NOTIFY_FCM.default_options.merge!(endpoint: other.url, token_uri: other.token_uri)
    fcm = legacy('API-KEY')
    response = nil
    output = capture_stderr { response = fcm.send_notification(%w[sender_mismatch-1 unregistered-2]) }
    assert_equal 'failed', response[:status]
    assert_includes response[:response], 'MismatchSenderId'
    assert_includes output, 'NOTICE: MismatchSenderId'
  end

  def test_CC_60_row_send_with_a_string_is_a_token_and_symbols_are_object_send
    fcm = legacy('API-KEY')
    with_deprecation_warnings(false) do
      assert_equal 1, fcm.send('ok-1')[:response]['success']
      assert_equal 'ok-1', sent['token']
      assert_equal 'B', fcm.send(:body)
      assert_equal 'T', fcm.send('title=', 'T')
      assert_equal 'T', fcm.send('title')
      assert_equal 'success', fcm.send(%w[ok-2])[:status]
    end
  end

  def test_CC_60_row_requiring_the_gem_loads_cgi_and_never_httparty
    lib = File.expand_path('../lib', __dir__)
    script = 'require "notify_fcm"; exit(defined?(CGI) && CGI.escape("a b") == "a+b" && !defined?(HTTParty) && ' \
             '!$LOADED_FEATURES.any? { |path| path.include?("httparty") } ? 0 : 1)'
    assert system(RbConfig.ruby, '--disable-gems', '-I', lib, '-e', script), 'cgi must load and httparty must not'
    _output, errors, status = Open3.capture3(RbConfig.ruby, '-w', '-I', lib, '-e', script)
    assert status.success?, 'requiring the gem must not fail under -w'
    assert_equal '', errors, 'requiring the gem must not warn under -w'
  end

  # --- NF-88: notices ------------------------------------------------------------------------------------------------

  def test_NF_88_the_deprecation_is_printed_only_while_deprecation_warnings_are_enabled
    off = with_deprecation_warnings(false) { capture_stderr { NOTIFY_FCM.new(@emulator.account.to_h) } }
    refute_includes off, 'DEPRECATION'
    on = with_deprecation_warnings(true) { capture_stderr { 2.times { NOTIFY_FCM.new(@emulator.account.to_h) } } }
    assert_equal 1, on.scan('[notify_fcm] DEPRECATION: NOTIFY_FCM is deprecated').size
    with_deprecation_warnings(false) { assert_equal false, NotifyFcm::Deprecation.enabled? }
    with_deprecation_warnings(true) { assert_equal true, NotifyFcm::Deprecation.enabled? }
  end

  def test_NF_88_notices_always_print_once_each_through_kernel_warn
    first = capture_stderr { 2.times { NotifyFcm::Deprecation.notice(:k, 'one thing') } }
    assert_equal "[notify_fcm] NOTICE: one thing\n", first
    previous = $VERBOSE
    begin
      $VERBOSE = nil
      assert_equal '', capture_stderr { NotifyFcm::Deprecation.notice(:silenced, 'quiet') }
    ensure
      $VERBOSE = previous
    end
  end

  # Kernel#warn calls Warning.warn from Ruby 2.5 on; before that there is nothing to hook.
  def test_NF_88_notices_reach_warning_warn_hooks
    skip 'Kernel#warn reaches Warning.warn from Ruby 2.5 on' unless defined?(::Warning) && ::Warning.respond_to?(:warn) && RUBY_VERSION >= '2.5'
    received = []
    active = true
    hook = Module.new do
      # Chains to the recorder of the warnings gate (CC-23) whenever it is not the one being observed.
      define_method(:warn) do |message, **options|
        if active
          received << message
        else
          options.empty? ? super(message) : super(message, **options)
        end
      end
    end
    Warning.extend(hook)
    NotifyFcm::Deprecation.notice(:hooked, 'for the hook')
    active = false
    assert(received.any? { |message| message.include?('NOTICE: for the hook') })
  end

  # --- NF-89: class-level configuration --------------------------------------------------------------------------

  def test_NF_89_class_level_timeouts_proxy_and_ca_are_merged_under_instance_options
    NOTIFY_FCM.default_timeout(7)
    NOTIFY_FCM.open_timeout(2)
    NOTIFY_FCM.read_timeout(8)
    NOTIFY_FCM.write_timeout(9)
    options = legacy('API-KEY').instance_variable_get(:@notify_fcm_client).instance_variable_get(:@connection_options)
    assert_equal [2, 8, 9], [options[:open_timeout], options[:read_timeout], options[:write_timeout]]
    wins = legacy('API-KEY', read_timeout: 3).instance_variable_get(:@notify_fcm_client).instance_variable_get(:@connection_options)
    assert_equal 3, wins[:read_timeout]
    NOTIFY_FCM.default_options.clear.merge!(@previous_options.merge(endpoint: @emulator.url, token_uri: @emulator.token_uri,
                                                                     ca_file: TestTls.ca_file, concurrency: 1))
    NOTIFY_FCM.default_timeout(0.2)
    @emulator.slow_seconds = 1
    slow = legacy('API-KEY')
    assert_raises(Net::ReadTimeout, Timeout::Error) { slow.send_notification('slow-1') }
    longer = legacy('API-KEY', timeout: 5)
    assert_equal 1, longer.send_notification('slow-1')[:response]['success']
  end

  def test_NF_89_http_proxy_and_the_ssl_ca_methods_write_class_level_options
    proxy = start_proxy
    NOTIFY_FCM.default_options.delete(:ca_file)
    NOTIFY_FCM.ssl_ca_file(TestTls.ca_file)
    NOTIFY_FCM.http_proxy('127.0.0.1', proxy.port, 'u', 'p')
    fcm = legacy('API-KEY')
    assert_equal 1, fcm.send_notification('ok-1')[:response]['success']
    assert_equal "Basic #{['u:p'].pack('m0')}", proxy.requests.first.headers['proxy-authorization']
    NOTIFY_FCM.default_options.delete(:ssl_ca_file)
    NOTIFY_FCM.ssl_ca_path(TestTls.ca_path)
    assert_equal TestTls.ca_path, NOTIFY_FCM.default_options[:ssl_ca_path]
    assert_equal 1, legacy('API-KEY').send_notification('ok-2')[:response]['success']
    NOTIFY_FCM.http_proxy('127.0.0.1')
    assert_nil NOTIFY_FCM.default_options[:http_proxyport]
  end

  def test_NF_89_the_other_httparty_class_methods_are_accepted_and_ignored_with_one_notice_each
    output = capture_stderr do
      NOTIFY_FCM::IGNORED_CLASS_METHODS.each do |name|
        2.times { assert_nil NOTIFY_FCM.public_send(name, 'anything', key: 'value'), name }
      end
    end
    NOTIFY_FCM::IGNORED_CLASS_METHODS.each do |name|
      assert_equal 1, output.scan("NOTIFY_FCM.#{name} is accepted and ignored").size, name
    end
    assert_includes NOTIFY_FCM::IGNORED_CLASS_METHODS, 'base_uri'
    assert_includes NOTIFY_FCM::IGNORED_CLASS_METHODS, 'maintain_method_across_redirects'
    assert_includes NOTIFY_FCM::IGNORED_CLASS_METHODS, 'disable_rails_query_string_format'
  end

  # NF-89: the names are those of HTTParty 0.15.0 to 0.25.1, a static scan of the 33 releases. An independent literal list,
  # so that dropping a name from IGNORED_CLASS_METHODS fails.
  HTTPARTY_IGNORED = %w[
    base_uri basic_auth ciphers connection_adapter cookies debug_output default_cookies default_cookies= default_params
    digest_auth disable_rails_query_string_format follow_redirects format foul headers logger
    maintain_method_across_redirects no_follow parser pem pkcs12 query_string_normalizer raise_on resend_on_redirect
    skip_decompression ssl_version uri_adapter
  ].freeze
  HTTPARTY_HONOURED = %w[default_options default_options= default_timeout open_timeout read_timeout write_timeout
                         http_proxy ssl_ca_file ssl_ca_path].freeze
  HTTPARTY_REQUEST_METHODS = %w[get post patch put delete move copy head options mkcol lock unlock build_request].freeze

  def test_NF_89_the_accepted_names_are_the_honoured_ones_the_ignored_ones_and_no_request_method
    assert_equal 27, HTTPARTY_IGNORED.size
    assert_equal HTTPARTY_IGNORED.sort, NOTIFY_FCM::IGNORED_CLASS_METHODS.sort
    HTTPARTY_IGNORED.each { |name| assert_respond_to NOTIFY_FCM, name }
    HTTPARTY_HONOURED.each { |name| assert_respond_to NOTIFY_FCM, name }
    HTTPARTY_REQUEST_METHODS.each { |name| refute NOTIFY_FCM.respond_to?(name), "NOTIFY_FCM.#{name} is not provided" }
  end

  # N-1: HTTParty's return values and the clearing http_proxy.
  def test_NF_89_the_setters_return_what_they_set_and_the_ignored_names_return_nil
    NOTIFY_FCM.default_options.clear
    assert_equal 5, NOTIFY_FCM.default_timeout(5)
    assert_equal 6, NOTIFY_FCM.open_timeout(6)
    assert_equal 7, NOTIFY_FCM.read_timeout(7)
    assert_equal 8, NOTIFY_FCM.write_timeout(8)
    assert_equal '/ca.pem', NOTIFY_FCM.ssl_ca_file('/ca.pem')
    assert_equal '/cas', NOTIFY_FCM.ssl_ca_path('/cas')
    assert_equal 'pw', NOTIFY_FCM.http_proxy('proxy', 3128, 'user', 'pw')
    assert_nil NOTIFY_FCM.http_proxy('proxy')
    capture_stderr { HTTPARTY_IGNORED.each { |name| assert_nil NOTIFY_FCM.public_send(name, 'x'), name } }
  end

  def test_NF_89_http_proxy_without_arguments_clears_the_proxy
    NOTIFY_FCM.default_options.clear
    NOTIFY_FCM.http_proxy('proxy', 3128, 'user', 'pw')
    NOTIFY_FCM.http_proxy
    options = NOTIFY_FCM.default_options
    assert_equal [nil, nil, nil, nil], options.values_at(:http_proxyaddr, :http_proxyport, :http_proxyuser, :http_proxypass)
    fcm = nil
    capture_stderr { fcm = NOTIFY_FCM.new('API-KEY', endpoint: @emulator.url, token_uri: @emulator.token_uri, ca_file: TestTls.ca_file) }
    assert_empty Array(connection_options_of(fcm)[:proxy])
  end

  # NF-89: as in 1.x (HTTParty set @default_options = {} when it was included, and Ruby copies class instance variables by
  # reference), a dup or clone of the class shares the original's options, whatever the order of use.
  def test_NF_89_a_copy_made_before_any_use_sees_the_originals_later_settings_on_its_first_read
    NOTIFY_FCM.default_options.clear
    [:dup, :clone].each do |kind|
      copy = NOTIFY_FCM.public_send(kind)
      NOTIFY_FCM.default_timeout 4
      assert_equal({ timeout: 4 }, copy.default_options, kind.to_s)
      NOTIFY_FCM.default_options.clear
    end
  end

  # The first scenario in a fresh process, where nothing has read NOTIFY_FCM's options before the copy is made: the class
  # must hold its Hash from its definition on, not create it lazily.
  def test_NF_89_the_class_holds_its_options_from_its_definition_so_a_copy_made_in_a_fresh_process_shares_them
    require 'open3'
    require 'rbconfig'
    script = 'require "notify_fcm"; copy = NOTIFY_FCM.dup; NOTIFY_FCM.default_timeout 4; print copy.default_options.inspect'
    output, status = Open3.capture2e(RbConfig.ruby, '-I', File.expand_path('../lib', __dir__), '-e', script)
    assert status.success?, output
    assert_equal({ timeout: 4 }.inspect, output)
  end

  def test_NF_89_a_copy_that_was_read_sees_the_originals_later_settings_and_the_original_sees_the_copys
    NOTIFY_FCM.default_options.clear
    copy = NOTIFY_FCM.dup
    assert_equal({}, copy.default_options)
    NOTIFY_FCM.default_timeout 4
    assert_equal({ timeout: 4 }, copy.default_options)
    copy.read_timeout 3
    assert_equal({ timeout: 4, read_timeout: 3 }, NOTIFY_FCM.default_options)
  end

  def test_NF_89_a_subclass_of_a_copy_inherits_from_the_copy
    NOTIFY_FCM.default_options.clear
    copy = NOTIFY_FCM.dup
    sub = Class.new(copy)
    copy.open_timeout 2
    assert_equal({ open_timeout: 2 }, sub.default_options)
    assigned = { timeout: 1 }
    copy.default_options = assigned
    assert_same assigned, copy.default_options, 'a Hash assigned to a copy is the one it reads back'
  end

  # N-3: the copy at +inherited+ is of the parent's own options, not of its merged view.
  def test_NF_89_a_subclass_starts_with_a_copy_of_its_parents_own_options
    NOTIFY_FCM.default_options.clear
    middle = Class.new(NOTIFY_FCM)
    NOTIFY_FCM.default_timeout 1
    leaf = Class.new(middle)
    NOTIFY_FCM.default_timeout 2
    assert_equal 2, leaf.default_options[:timeout]
  end

  # SF-1: building a client iterates a copy, so a setter that adds a key on another thread cannot break it.
  class PausingOptions < Hash
    attr_accessor :armed, :paused, :release

    def each(&block)
      first = true
      super() do |name, value|
        block.call(name, value)
        next unless first && armed
        first = false
        paused << true
        release.pop
      end
    end
  end

  def test_NF_89_a_setter_that_adds_a_key_while_a_client_is_being_built_does_not_break_the_build
    original = NOTIFY_FCM.default_options
    options = PausingOptions.new
    options.replace(original)
    options.paused = Queue.new
    options.release = Queue.new
    NOTIFY_FCM.default_options = options
    options.armed = true
    outcome = nil
    builder = Thread.new { outcome = begin; capture_stderr { NOTIFY_FCM.new('API-KEY') }; :built; rescue StandardError => e; e; end }
    bounded_pop(options.paused)
    options.armed = false
    NOTIFY_FCM.write_timeout 1 # a key that is not present yet
    options.release << true
    join_all([builder])
    assert_equal :built, outcome
  ensure
    NOTIFY_FCM.default_options = original
  end

  def test_NF_89_unknown_class_level_options_are_ignored_with_a_notice_and_string_keys_work
    NOTIFY_FCM.default_options['timeout'] = 4
    NOTIFY_FCM.default_options[:whatever] = 1
    fcm = legacy('API-KEY')
    assert_includes @output, 'NOTIFY_FCM ignores these options: whatever'
    assert_equal 4, fcm.instance_variable_get(:@notify_fcm_client).instance_variable_get(:@connection_options)[:read_timeout]
    NOTIFY_FCM.default_options.delete('timeout')
    NOTIFY_FCM.default_options.delete(:whatever)
  end

  def test_NF_89_subclasses_start_from_a_copy
    NOTIFY_FCM.default_timeout(11)
    child = Class.new(NOTIFY_FCM)
    assert_equal 11, child.default_options[:timeout]
    child.default_timeout(12)
    assert_equal [11, 12], [NOTIFY_FCM.default_options[:timeout], child.default_options[:timeout]]
  end

  # --- phase-2 review: dry runs, topics and conditions, notification keys, error cases ------------------------------

  def subclass_with(body_changes)
    Class.new(NOTIFY_FCM) do
      define_method(:build_body) { |ids, options = {}| super(ids, options).merge(body_changes) }
    end
  end

  def test_NF_83_dry_run_in_the_body_is_a_validate_only_send_with_the_legacy_dry_run_answer
    fcm = nil
    capture_stderr { fcm = subclass_with(dry_run: true).new('API-KEY') }
    fcm.body = 'B'
    result = fcm.send_notification(%w[ok-1 unregistered-2 ok-3])
    assert_equal [true] * 3, @emulator.messages.map { |sent| sent['validate_only'] }
    document = result[:response]
    assert_equal [-1, 2, 1], [document['multicast_id'], document['success'], document['failure']]
    assert_equal [{ 'message_id' => 'fake_message_id' }, { 'error' => 'NotRegistered' },
                  { 'message_id' => 'fake_message_id' }], document['results']
    assert_equal 'ok-1', sent['token'], 'the request body is the 1.x one: dry_run is not sent as a field'
  end

  def test_NF_80_the_validate_only_and_dry_run_options_make_every_send_a_dry_run
    [{ validate_only: true }, { dry_run: true }, { 'dry_run' => true }].each_with_index do |options, index|
      result = legacy('API-KEY', options).send_notification(['ok-1'])
      assert_equal true, @emulator.messages[index]['validate_only'], options.inspect
      assert_equal [-1, [{ 'message_id' => 'fake_message_id' }]], result[:response].values_at('multicast_id', 'results')
    end
    @emulator.messages.clear if @emulator.messages.respond_to?(:clear)
    assert_equal '', @output
    live = legacy('API-KEY', validate_only: false)
    live.send_notification(['ok-9'])
    refute @emulator.messages.last.key?('validate_only')
    refute_equal(-1, live.send_notification(['ok-9'])[:response]['multicast_id'])
  end

  def test_NF_80_the_dry_run_client_is_created_lazily_once_per_instance
    fcm = legacy('API-KEY')
    assert_nil fcm.instance_variable_get(:@notify_fcm_dry_client)
    fcm.send_notification(['ok-1'])
    assert_nil fcm.instance_variable_get(:@notify_fcm_dry_client), 'a live send needs no dry-run client'
    dry = legacy('API-KEY', dry_run: true)
    2.times { dry.send_notification(['ok-2']) }
    first = dry.instance_variable_get(:@notify_fcm_dry_client)
    refute_nil first
    dry.send_notification(['ok-3'])
    assert_same first, dry.instance_variable_get(:@notify_fcm_dry_client)
    refute_respond_to dry.instance_variable_get(:@notify_fcm_client), :dry_run_client
  end

  def test_NF_83_a_dry_run_topic_send_has_the_fake_message_id
    fcm = nil
    capture_stderr { fcm = subclass_with(to: '/topics/news', dry_run: true).new('API-KEY') }
    fcm.body = 'B'
    assert_equal({ status: 'success', response: { 'message_id' => 'fake_message_id' } }, fcm.send_notification(['x']))
    assert_equal ['news', true], [sent['topic'], @emulator.messages[0]['validate_only']]
  end

  def test_NF_83_to_and_condition_from_build_body_send_one_message_to_that_target
    topic = subclass_with(to: '/topics/news')
    condition = subclass_with(condition: "'a' in topics && 'b' in topics")
    token = subclass_with(to: 'ok-5')
    answers = [topic, condition, token].map do |klass|
      fcm = nil
      capture_stderr { fcm = klass.new('API-KEY') }
      fcm.body = 'B'
      fcm.send_notification(%w[ignored-1 ignored-2])
    end
    assert_equal 3, @emulator.messages.size, 'one message per send, whatever the number of tokens'
    assert_equal 'news', sent(0)['topic']
    refute sent(0).key?('token')
    assert_equal "'a' in topics && 'b' in topics", sent(1)['condition']
    assert_equal 'ok-5', sent(2)['token']
    [0, 1].each do |index|
      assert_equal 'success', answers[index][:status]
      assert_equal ['message_id'], answers[index][:response].keys
      assert_kind_of String, answers[index][:response]['message_id']
    end
    assert_equal [1, 0], answers[2][:response].values_at('success', 'failure') # a token in "to": the multicast shape
  end

  def test_NF_84_a_topic_message_id_that_is_all_digits_is_an_integer_and_errors_use_the_topic_names
    answers = { 'numeric_id' => nil, 'quota' => nil, 'unregistered' => nil, 'internal' => nil, 'payload_error' => nil,
                'unavailable' => nil, 'third_party' => nil }
    answers.keys.each do |name|
      fcm = nil
      capture_stderr { fcm = subclass_with(to: "/topics/#{name}").new('API-KEY') }
      fcm.body = 'B'
      answers[name] = fcm.send_notification(['x'])
    end
    assert_kind_of Integer, answers['numeric_id'][:response]['message_id']
    assert_equal({ 'error' => 'TopicsMessageRateExceeded' }, answers['quota'][:response])
    assert_equal({ 'error' => 'NotRegistered' }, answers['unregistered'][:response])
    # request-level failures are 1.x's failed hashes, so callers that retry on them still do
    assert_equal({ status: 'failed', response: 'FCM internal server error!' }, answers['internal'])
    assert_equal({ status: 'failed', response: 'Json Fields are invalid' }, answers['payload_error'])
    assert_equal({ status: 'failed', response: 'Server is temporarily unavailable.' }, answers['unavailable'])
    assert_equal({ status: 'failed', response: 'Authentication Error!' }, answers['third_party'])
  end

  def test_NF_83_a_topic_path_among_the_tokens_is_rejected_by_fcm_as_an_invalid_registration
    result = legacy('API-KEY').send_notification(['/topics/news', 'ok-1'])
    assert_equal [{ 'error' => 'InvalidRegistration' }, { 'message_id' => result[:response]['results'][1]['message_id'] }],
                 result[:response]['results']
  end

  def test_NF_87_the_facade_keeps_no_connection_open_after_a_topic_send
    fcm = nil
    capture_stderr { fcm = subclass_with(to: '/topics/news').new('API-KEY') }
    fcm.body = 'B'
    2.times { fcm.send_notification(['x']) }
    pool = fcm.instance_variable_get(:@notify_fcm_client).instance_variable_get(:@pool)
    assert_equal 0, pool.idle_count
  end

  def test_NF_84_an_authentication_failure_on_a_topic_send_is_the_1x_answer
    @emulator.script('unauthenticated-topic', [:unauthenticated, :unauthenticated])
    fcm = nil
    capture_stderr { fcm = subclass_with(to: '/topics/unauthenticated-topic').new('API-KEY') }
    fcm.body = 'B'
    assert_equal({ status: 'failed', response: 'Authentication Error!' }, fcm.send_notification(['x']))
  end

  def test_NF_83_every_legacy_notification_key_is_mapped
    keys = Class.new(NOTIFY_FCM) do
      def message_body
        { notification: { title: 'T', body: body, icon: 'ic', sound: 'snd', color: '#112233', tag: 'tg',
                          click_action: 'https://example.com/open', android_channel_id: 'chan', badge: '7',
                          subtitle: 'sub', body_loc_key: 'BK', body_loc_args: %w[a b], title_loc_key: 'TK',
                          title_loc_args: '["x"]' } }
      end
    end
    fcm = nil
    capture_stderr { fcm = keys.new('API-KEY') }
    fcm.body = 'B'
    assert_equal '', capture_stderr { fcm.send_notification(['ok-1']) }, 'every key is known: no notice'
    android = sent['android']['notification']
    assert_equal({ 'icon' => 'ic', 'color' => '#112233', 'sound' => 'snd', 'tag' => 'tg',
                   'click_action' => 'https://example.com/open', 'channel_id' => 'chan', 'body_loc_key' => 'BK',
                   'body_loc_args' => %w[a b], 'title_loc_key' => 'TK', 'title_loc_args' => ['x'],
                   'default_vibrate_timings' => true }, android)
    aps = sent['apns']['payload']['aps']
    assert_equal 7, aps['badge']
    assert_equal 'https://example.com/open', aps['category']
    assert_equal({ 'subtitle' => 'sub', 'loc-key' => 'BK', 'loc-args' => %w[a b], 'title-loc-key' => 'TK',
                   'title-loc-args' => ['x'] }, aps['alert'])
    assert_equal({ 'notification' => { 'icon' => 'ic' }, 'fcm_options' => { 'link' => 'https://example.com/open' } },
                 sent['webpush'])
  end

  def test_NF_83_a_click_action_that_is_not_an_https_url_has_no_webpush_link_and_bad_values_are_omitted_with_a_notice
    keys = Class.new(NOTIFY_FCM) do
      def message_body
        { notification: { title: 'T', body: body, click_action: 'OPEN_ACTIVITY', badge: 'many', body_loc_args: 'not json',
                          title_loc_args: [1, 2], mystery: 'x', other: 'y' }, data: { 'k' => 'v' } }
      end
    end
    fcm = nil
    capture_stderr { fcm = keys.new('API-KEY') }
    fcm.body = 'B'
    output = capture_stderr { fcm.send_notification(['ok-1']) }
    refute sent.key?('webpush')
    assert_equal 'OPEN_ACTIVITY', sent['android']['notification']['click_action']
    assert_equal({ 'category' => 'OPEN_ACTIVITY' }, sent['apns']['payload']['aps'])
    assert_includes output, 'NOTIFY_FCM ignores these notification keys: mystery, other'
    assert_includes output, 'ignores a badge'
    assert_equal 1, output.scan('ignores *_loc_args').size
    assert_nil sent['android']['notification']['body_loc_args']
    assert_nil sent['android']['notification']['title_loc_args']
    other = Class.new(NOTIFY_FCM) do
      def message_body
        { notification: { body: body, badge: 4, body_loc_args: '5', click_action: 12 } }
      end
    end
    capture_stderr { other.new('API-KEY').tap { |instance| instance.body = 'B' }.send_notification(['ok-2']) }
    assert_equal 4, sent(1)['apns']['payload']['aps']['badge']
    refute sent(1).key?('webpush')
  end

  def test_NF_83_a_time_to_live_of_zero_expires_at_once
    zero = subclass_with(time_to_live: 0)
    fcm = nil
    capture_stderr { fcm = zero.new('API-KEY') }
    fcm.body = 'B'
    fcm.send_notification(['ok-1'])
    assert_equal '0s', sent['android']['ttl']
    assert_equal '0', sent['apns']['headers']['apns-expiration']
  end

  def test_NF_84_any_429_for_a_token_is_device_message_rate_exceeded
    result = legacy('API-KEY').send_notification(%w[ok-1 throttled-2])
    assert_equal [{ 'error' => 'DeviceMessageRateExceeded' }], result[:response]['results'].last(1)
  end

  def test_NF_87_the_response_answers_like_an_httparty_response
    response = NOTIFY_FCM::Response.new(200, '{"success":2,"results":[{"message_id":"m"}]}')
    assert_equal 2, response['success']
    assert_equal ['success', 'results'], response.keys
    assert_equal 2, response.fetch('success')
    assert response.respond_to?(:keys)
    assert response.respond_to?(:code)
    refute response.respond_to?(:no_such_method)
    assert_raises(NoMethodError) { response.no_such_method }
    assert_equal 200, response.code
    empty = NOTIFY_FCM::Response.new(401, '')
    assert_raises(NoMethodError) { empty.keys }
    refute empty.respond_to?(:keys)
  end

  def test_NF_86_a_string_that_is_not_valid_utf_8_is_a_token_and_never_an_encoding_error
    fcm = legacy('API-KEY')
    result = nil
    capture_stderr { result = fcm.send("\xFF\xFE") }
    assert_equal [{ 'error' => 'InvalidRegistration' }], result[:response]['results']
    assert_empty @emulator.messages
  end

  def test_NF_83_a_reserved_data_key_is_a_per_token_invalid_data_key_and_other_invalid_messages_are_json_errors
    fcm = legacy('API-KEY')
    fcm.data = { 'from' => 'me' }
    result = fcm.send_notification(%w[ok-1 ok-2])
    assert_equal [0, 2, [{ 'error' => 'InvalidDataKey' }] * 2],
                 result[:response].values_at('success', 'failure', 'results')
    assert_kind_of Integer, result[:response]['multicast_id']
    topic = subclass_with(to: '/topics/news')
    capture_stderr { fcm = topic.new('API-KEY') }
    fcm.body = 'B'
    fcm.data = { 'google.sent_time' => 'x' }
    assert_equal({ status: 'success', response: { 'error' => 'InvalidDataKey' } }, fcm.send_notification(['x']))
    fcm.data = { 'k' => 1 }
    fcm.data = { 'k' => 'v', 'nested' => { 'x' => Float::NAN } }
    assert_equal({ status: 'failed', response: 'Json Fields are invalid' }, fcm.send_notification(['x']))
    fcm.data = nil
    bad_topic = subclass_with(to: '/topics/has space')
    capture_stderr { fcm = bad_topic.new('API-KEY') }
    fcm.body = 'B'
    assert_equal({ status: 'failed', response: 'Json Fields are invalid' }, fcm.send_notification(['x']))
    assert_empty @emulator.messages
  end

  # --- second phase-2 review ----------------------------------------------------------------------------------------

  def fake_ids?(result, count)
    result[:response]['results'] == [{ 'message_id' => 'fake_message_id' }] * count
  end

  def test_NF_80_credentials_from_an_io_are_read_once_so_dry_runs_work
    fcm = legacy(StringIO.new(@emulator.account.to_json), dry_run: true)
    2.times { assert fake_ids?(fcm.send_notification(['ok-1']), 1) }
    assert_equal [true, true], @emulator.messages.map { |body| body['validate_only'] }
    per_request = nil
    capture_stderr { per_request = subclass_with(dry_run: true).new(File.open(@credentials.path)) }
    per_request.body = 'B'
    assert fake_ids?(per_request.send_notification(['ok-2']), 1)
    live = legacy(StringIO.new(@emulator.account.to_json))
    assert_equal 1, live.send_notification(['ok-3'])[:response]['success']
  end

  def test_NF_80_a_file_removed_or_a_hash_changed_after_new_does_not_matter
    copy = Tempfile.new(['copy', '.json'])
    copy.write(@emulator.account.to_json)
    copy.flush
    from_file = subclass_with(dry_run: true)
    from_path = nil
    capture_stderr { from_path = from_file.new(copy.path) }
    from_path.body = 'B'
    copy.close!
    assert fake_ids?(from_path.send_notification(['ok-1']), 1)
    account = @emulator.account.to_h
    account['private_key'] = account['private_key'].dup # a String that can be scrubbed in place
    from_hash = legacy(account, validate_only: true)
    account['private_key'].replace('scrubbed')
    account.clear
    assert fake_ids?(from_hash.send_notification(['ok-2']), 1)
    assert_equal 1, legacy(@emulator.account.to_h).send_notification(['ok-3'])[:response]['success']
    with_extras = legacy(@emulator.account.to_h.merge('quota_project' => 7, 'extras' => { 'n' => 1 })) # not only Strings
    assert_equal 1, with_extras.send_notification(['ok-4'])[:response]['success']
  end

  def test_NF_80_no_instance_variable_holds_the_credentials_on_the_environment_route
    fcm = legacy('AAAAexample:legacy-server-key', dry_run: true)
    fcm.send_notification(['ok-1'])
    assert_includes fcm.instance_variables, :@notify_fcm_dry_client
    (fcm.instance_variables - [:@notify_fcm_client, :@notify_fcm_dry_client]).each do |name|
      refute_includes fcm.instance_variable_get(name).inspect, 'PRIVATE KEY', name.to_s
    end
    refute_includes fcm.to_yaml, 'PRIVATE KEY' if fcm.respond_to?(:to_yaml)
  end

  def test_NF_87_the_response_is_a_plain_class_that_answers_for_the_parsed_body
    seen = nil
    watcher = Class.new(NOTIFY_FCM) do
      define_method(:response_builder) do |response|
        seen = response
        super(response)
      end
    end
    fcm = nil
    capture_stderr { fcm = watcher.new('API-KEY') }
    fcm.body = 'B'
    fcm.send_notification(['ok-1'])
    assert_match(/\A0:\d+\z/, seen['results'][0]['message_id'])
    assert_equal seen.parsed_response, seen.to_h
    assert_equal %w[canonical_ids failure multicast_id results success], seen.to_a.map(&:first).sort
    assert_equal seen.parsed_response.keys, seen.each.map(&:first)
    assert_equal 1, seen.fetch('success')
    refute_kind_of Struct, seen
    refute_includes NOTIFY_FCM::Response.public_instance_methods, :method_missing
  end

  def test_NF_87_the_response_answers_dig
    skip 'Hash#dig exists from Ruby 2.3' unless {}.respond_to?(:dig)
    seen = NOTIFY_FCM::Response.new(200, '{"results":[{"message_id":"0:1"}]}')
    assert_equal '0:1', seen.dig('results', 0, 'message_id')
  end

  def test_NF_83_binary_and_latin_1_strings_inside_a_data_hash_reach_fcm_as_utf_8_without_a_warning
    fcm = legacy('API-KEY')
    fcm.data = { 'binary' => { 'text' => "caf\xC3\xA9".b }, 'latin' => ["caf\xE9".dup.force_encoding('ISO-8859-1')],
                 'plain' => 'x' }
    result = nil
    assert_equal '', capture_stderr { result = fcm.send_notification(['ok-1']) }
    assert_equal 'success', result[:status]
    data = sent['data']
    assert_equal({ 'text' => "caf\u00e9" }, JSON.parse(data['binary']))
    assert_equal ["caf\u00e9"], JSON.parse(data['latin'])
    assert_equal Encoding::UTF_8, data['binary'].encoding
    fcm.data = { 'broken' => { 'text' => "\xFF\xFE" } }
    assert_equal({ status: 'failed', response: 'Json Fields are invalid' }, fcm.send_notification(['ok-2']))
  end

  def test_NF_80_the_notice_never_shows_the_value_and_nil_means_the_default_without_a_notice
    emulator = start_emulator
    options = { endpoint: emulator.url, token_uri: emulator.token_uri, ca_file: TestTls.ca_file }
    fcm = nil
    quiet = capture_stderr { fcm = NOTIFY_FCM.new(emulator.account.to_h, options.merge(timeout: nil, open_timeout: nil)) }
    refute_includes quiet, 'ignores a timeout'
    assert_equal 60, connection_options_of(fcm)[:open_timeout]
    output = capture_stderr { NOTIFY_FCM.new(emulator.account.to_h, options.merge(timeout: 'from-env-5')) }
    assert_includes output, 'ignores a timeout option'
    refute_includes output, 'from-env-5'
  end
end

# frozen_string_literal: true

require_relative 'test_helper'
require 'yaml'
require 'stringio'
require 'pathname'
require 'tmpdir'
require 'fileutils'

# A subclass with a variable of its own, named so that YAML and Marshal can write its class.
class SerializedFacade < NOTIFY_FCM
  attr_accessor :channel

  def initialize(*arguments)
    super
    @channel = 'news'
  end
end

# A 1.x subclass that wrote its own YAML (api key and body, no options).
class EncodeOnlyFacade < NOTIFY_FCM
  def encode_with(coder)
    coder['api_key'] = instance_variable_get(:@api_key)
    coder['body'] = body
  end
end

# A 1.x subclass with its own, unrelated image, data and click_action accessors (message_body not overridden). A
# subclass keeps the class options it copied when defined and those it has read (HTTParty's rule, NF-89), so tests
# that load one give it explicit options.
class OwnAccessorsFacade < NOTIFY_FCM
  attr_accessor :data, :image, :click_action
end

# A 1.x subclass that owns the names the facade could be tempted to use: a client and a dry run of its own, and
# private helpers called transport, connect, build_client and dry_client.
class OwnNamesFacade < NOTIFY_FCM
  attr_accessor :client, :dry_run

  def build_body(registration_ids, options = {})
    super.merge(dry_run: dry_run)
  end

  private

  def transport
    raise 'the facade must not call the subclass helper transport'
  end

  def connect
    raise 'the facade must not call the subclass helper connect'
  end

  def build_client
    raise 'the facade must not call the subclass helper build_client'
  end

  def dry_client
    raise 'the facade must not call the subclass helper dry_client'
  end
end

# NF-91: a NOTIFY_FCM survives YAML and Marshal as a 1.x object did (DelayedJob stores `fcm.delay.send_notification` as
# YAML, Rails.cache uses Marshal). Every object is loaded and then sends through the emulator.
class LegacySerializationTest < NotifyFcmTest
  include LegacyFacadeSetup

  LEGACY_KEY = 'AAAAexample:legacy-server-key'

  def yaml_load(text)
    YAML.respond_to?(:unsafe_load) ? YAML.unsafe_load(text) : YAML.load(text)
  end

  def round_trips(fcm)
    { 'yaml' => capture_stderr_value { yaml_load(YAML.dump(fcm)) },
      'marshal' => capture_stderr_value { Marshal.load(Marshal.dump(fcm)) } }
  end

  def capture_stderr_value
    value = nil
    capture_stderr { value = yield }
    value
  end

  def assert_sends(fcm, token = 'ok-1')
    result = nil
    capture_stderr { result = fcm.send_notification([token]) }
    assert_equal 'success', result[:status]
    assert_equal 1, result[:response]['success']
  end

  def test_NF_91_a_client_built_from_a_hash_survives_yaml_and_marshal
    fcm = legacy(@emulator.account.to_h)
    fcm.title = 'Hello'
    round_trips(fcm).each do |format, loaded|
      assert_kind_of NOTIFY_FCM, loaded, format
      refute loaded.instance_variable_defined?(:@notify_fcm_client), "#{format}: loading builds no client"
      assert_equal %w[B Hello], [loaded.body, loaded.title], format
      assert_sends loaded
      assert loaded.instance_variable_defined?(:@notify_fcm_client), "#{format}: the first send builds it"
      assert_equal 'Hello', sent(@emulator.messages.size - 1)['notification']['title'], format
    end
  end

  def test_NF_91_a_client_built_from_a_file_path_survives
    fcm = legacy(@credentials.path)
    round_trips(fcm).each_value { |loaded| assert_sends loaded }
  end

  def test_NF_91_a_legacy_key_on_the_environment_route_survives_and_the_dump_has_no_private_key
    fcm = legacy(LEGACY_KEY)
    yaml = YAML.dump(fcm)
    marshal = Marshal.dump(fcm)
    [yaml, marshal].each do |dump|
      refute_includes dump, 'PRIVATE KEY'
      refute_includes dump, 'private_key'
      assert_includes dump, LEGACY_KEY
    end
    assert_sends capture_stderr_value { yaml_load(yaml) }
    assert_sends capture_stderr_value { Marshal.load(marshal) }
  end

  def test_NF_91_a_dump_holds_the_variables_of_the_object_and_nothing_of_the_connection
    fcm = legacy(@emulator.account.to_h, timeout: 5)
    fcm.send_notification(['ok-1']) # the client now exists, with a token and a pool
    document = yaml_load_safely_keys(YAML.dump(fcm))
    assert_equal %w[api_key body options], document.sort
    refute_includes YAML.dump(fcm), 'Proc'
    assert_equal [:@api_key, :@body, :@options], Marshal.load(Marshal.dump(fcm)).instance_variables.sort - internal_variables
  end

  def yaml_load_safely_keys(text)
    YAML.load(text.sub(/\A--- !ruby\/object:\S+/, '---')).keys
  end

  def internal_variables
    NOTIFY_FCM.const_get(:INTERNAL_VARIABLES)
  end

  def test_NF_91_the_variables_of_a_subclass_are_kept
    fcm = nil
    capture_stderr { fcm = SerializedFacade.new(@emulator.account.to_h, NOTIFY_FCM.default_options.dup) } # a subclass copied the options when it was defined
    fcm.body = 'B'
    fcm.channel = 'sports'
    round_trips(fcm).each do |format, loaded|
      assert_kind_of SerializedFacade, loaded, format
      assert_equal 'sports', loaded.channel, format
      assert_sends loaded
    end
  end

  def test_NF_91_a_yaml_document_written_by_1x_loads_and_sends
    document = "--- !ruby/object:NOTIFY_FCM\napi_key: #{LEGACY_KEY}\noptions: {}\nbody: Old body\ntitle: Old title\n"
    loaded = capture_stderr_value { yaml_load(document) }
    assert_equal ['Old body', 'Old title'], [loaded.body, loaded.title]
    assert_sends loaded
    assert_equal 'Old title', sent['notification']['title']
  end

  # What 1.x wrote: an ordinary object dump (no marshal_dump) with the variables only.
  def test_NF_91_an_object_restored_from_a_1x_marshal_dump_builds_its_client_on_first_use
    plain = Object.new
    plain.instance_variable_set(:@api_key, LEGACY_KEY)
    plain.instance_variable_set(:@options, {})
    plain.instance_variable_set(:@body, 'Old body')
    bytes = Marshal.dump(plain).sub(":\vObject".b, ":\x0fNOTIFY_FCM".b)
    loaded = capture_stderr_value { Marshal.load(bytes) }
    assert_kind_of NOTIFY_FCM, loaded
    refute loaded.instance_variable_defined?(:@notify_fcm_client)
    assert_sends loaded
    assert loaded.instance_variable_defined?(:@notify_fcm_client)
  end

  def test_NF_91_delayed_job_style_calls_work_after_loading
    fcm = legacy(@emulator.account.to_h)
    loaded = capture_stderr_value { yaml_load(YAML.dump(fcm)) }
    result = nil
    capture_stderr { result = loaded.send(:send_notification, %w[ok-1 ok-2]) }
    assert_equal 2, result[:response]['success']
    again = capture_stderr_value { Marshal.load(Marshal.dump(fcm)) }
    capture_stderr { result = again.send(:send_notification, %w[ok-3]) }
    assert_equal 1, result[:response]['success']
  end

  def test_NF_91_an_object_built_from_an_io_cannot_be_dumped
    fcm = legacy(StringIO.new(@emulator.account.to_json))
    [lambda { YAML.dump(fcm) }, lambda { Marshal.dump(fcm) }].each do |dump|
      error = assert_raises(TypeError) { dump.call }
      assert_includes error.message, 'stream without a path'
      assert_includes error.message, 'GOOGLE_APPLICATION_CREDENTIALS'
    end
  end

  def test_NF_91_an_object_built_from_a_pipe_cannot_be_dumped
    reader, writer = IO.pipe
    writer.write(@emulator.account.to_json)
    writer.close
    fcm = legacy(reader)
    assert_raises(TypeError) { Marshal.dump(fcm) }
    assert_raises(TypeError) { YAML.dump(fcm) }
  ensure
    [reader, writer].each { |pipe| pipe.close if pipe && !pipe.closed? }
  end

  # S-B: anything with a path (Pathname, File) is dumped as that path, not refused as a stream.
  def test_NF_91_an_object_built_from_a_pathname_survives_yaml_and_marshal_and_sends_after_loading
    fcm = legacy(Pathname.new(@credentials.path))
    fcm.title = 'From a Pathname'
    round_trips(fcm).each do |format, loaded|
      assert_equal @credentials.path, loaded.instance_variable_get(:@api_key), format
      assert_sends loaded
      assert_equal 'From a Pathname', sent(@emulator.messages.size - 1)['notification']['title'], format
    end
  end

  def test_NF_91_an_object_built_from_a_file_survives_yaml_and_marshal_and_sends_after_loading
    File.open(@credentials.path) do |file|
      fcm = legacy(file)
      round_trips(fcm).each do |format, loaded|
        assert_equal file.path, loaded.instance_variable_get(:@api_key), format
        assert_sends loaded
      end
    end
  end

  def with_own_credentials_file
    file = Tempfile.new(['own_account', '.json'])
    file.write(@emulator.account.to_json)
    file.flush
    yield file.path
  ensure
    file.close! if file
  end

  # N-b: loading never raises and never reads the credentials; a send that cannot build the client fails the way
  # 1.x failed without credentials, with one notice, and the next send tries again.
  def test_NF_91_loading_a_dump_whose_credentials_file_is_gone_succeeds_and_the_first_send_fails_then_recovers
    with_env('GOOGLE_APPLICATION_CREDENTIALS', nil) do
      with_own_credentials_file do |path|
        content = File.read(path)
        fcm = legacy(path)
        notices = ''
        { 'yaml' => YAML.dump(fcm), 'marshal' => Marshal.dump(fcm) }.each do |format, dump|
          File.delete(path)
          loaded = nil
          capture_stderr { loaded = format == 'yaml' ? yaml_load(dump) : Marshal.load(dump) }
          assert_kind_of NOTIFY_FCM, loaded, format
          2.times do
            result = nil
            notices += capture_stderr { result = loaded.send_notification(%w[ok-1]) }
            assert_equal({ status: 'failed', response: 'Authentication Error!' }, result, format)
          end
          File.write(path, content)
          assert_sends loaded
        end
        assert_equal 1, notices.scan('was not given a service account').size, 'one notice for every failed send'
      end
    end
  end

  def test_NF_91_a_credentials_file_that_became_unusable_fails_the_send_with_one_notice_and_is_tried_again
    with_env('GOOGLE_APPLICATION_CREDENTIALS', nil) do
      with_own_credentials_file do |path|
        content = File.read(path)
        loaded = capture_stderr_value { Marshal.load(Marshal.dump(legacy(path))) }
        File.write(path, '{"type": "authorized_user"}')
        notices = ''
        2.times do
          result = nil
          notices += capture_stderr { result = loaded.send_notification(%w[ok-1]) }
          assert_equal({ status: 'failed', response: 'Authentication Error!' }, result)
        end
        assert_equal 1, notices.scan('could not create its FCM client').size
        File.write(path, content)
        assert_sends loaded
      end
    end
  end

  # SF-1: a credentials file that cannot be read is a ConfigurationError (no cause) at construction and at a lazy build.
  # Yields the path and content of a credentials file of the unprivileged user "nobody" (65534) and, as the block
  # chmods it to 000, the checks must see an unreadable file. A non-root process is that user; as root (CC-71) the
  # block runs in a forked child that dropped to 65534, which reports through its exit status.
  def with_unreadable_credentials
    with_env('GOOGLE_APPLICATION_CREDENTIALS', nil) do
      directory = Dir.mktmpdir('notify_fcm_unreadable')
      path = File.join(directory, 'service_account.json')
      begin
        File.chmod(0o755, directory)
        File.write(path, @emulator.account.to_json)
        if Process.uid.zero?
          skip 'a root process needs fork to drop to another user' unless Process.respond_to?(:fork)
          File.chown(65_534, 65_534, path)
          ca_copy = File.join(directory, 'ca.pem') # the unprivileged user reads its own copy of the emulator's CA
          File.write(ca_copy, File.read(TestTls.ca_file))
          File.chmod(0o644, ca_copy)
          pid = fork do
            status = begin
              drop_to_nobody
              NOTIFY_FCM.default_options[:ca_file] = ca_copy
              yield path, File.read(path)
              0
            rescue Exception => e # an assertion failure is not a StandardError
              $stderr.puts "#{e.class}: #{e.message}"
              1
            end
            exit!(status)
          end
          assert_equal 0, bounded_wait(pid).exitstatus, 'the checks failed in the child that runs as user 65534'
        else
          yield path, File.read(path)
        end
      ensure
        File.chmod(0o600, path) if File.exist?(path)
        FileUtils.remove_entry(directory)
      end
    end
  end

  def test_NF_91_construction_with_an_unreadable_credentials_file_is_a_configuration_error_without_a_cause
    with_unreadable_credentials do |path, _content|
      File.chmod(0o000, path)
      error = nil
      capture_stderr { error = (begin; NOTIFY_FCM.new(path); rescue NotifyFcm::ConfigurationError => e; e; end) }
      assert_equal 'credentials cannot be read', error.message
      assert_nil error.cause if error.respond_to?(:cause)
      client_error = begin; NotifyFcm::Client.new(credentials: path); rescue NotifyFcm::ConfigurationError => e; e; end
      assert_equal 'credentials cannot be read', client_error.message
      assert_nil client_error.cause if client_error.respond_to?(:cause)
    end
  end

  def test_NF_91_a_loaded_object_whose_credentials_file_became_unreadable_fails_the_send_with_one_notice_and_inspects
    with_unreadable_credentials do |path, _content|
      fcm = legacy(path)
      notices = ''
      { 'yaml' => YAML.dump(fcm), 'marshal' => Marshal.dump(fcm) }.each do |format, dump|
        File.chmod(0o000, path)
        loaded = capture_stderr_value { format == 'yaml' ? yaml_load(dump) : Marshal.load(dump) }
        assert_equal '#<NOTIFY_FCM client not built yet>', loaded.inspect, format
        2.times do
          result = nil
          notices += capture_stderr { result = loaded.send_notification(%w[ok-1]) }
          assert_equal({ status: 'failed', response: 'Authentication Error!' }, result, format)
        end
        assert_equal '#<NOTIFY_FCM without credentials>', loaded.inspect, "#{format}: after a failed build"
        File.chmod(0o600, path)
        assert_sends loaded
        assert_match(/project_id=/, loaded.inspect)
      end
      assert_equal 1, notices.scan('could not create its FCM client: credentials cannot be read').size, 'one notice'
    end
  end

  # SF-A (NF-10): every way a credentials source can fail to be read is a ConfigurationError without a cause, in both
  # entry points.
  class FailingStream
    def read
      raise IOError, 'the stream failed'
    end
  end

  def assert_unreadable_source(source, label)
    entries = { 'Client.new' => lambda { NotifyFcm::Client.new(credentials: source) },
                'NOTIFY_FCM.new' => lambda { capture_stderr { NOTIFY_FCM.new(source) } } }
    entries.each do |name, entry|
      error = assert_raises(NotifyFcm::ConfigurationError, "#{label}: #{name}") { entry.call }
      assert_equal 'credentials cannot be read', error.message, "#{label}: #{name}"
      assert_nil error.cause, "#{label}: #{name}" if error.respond_to?(:cause)
    end
  end

  def test_NF_10_a_credentials_stream_or_pathname_that_cannot_be_read_is_a_configuration_error_without_a_cause
    with_env('GOOGLE_APPLICATION_CREDENTIALS', nil) do
      Dir.mktmpdir('notify_fcm_streams') do |directory|
        assert_unreadable_source(Pathname.new(File.join(directory, 'missing.json')), 'a Pathname to a missing file')
        closed = File.open(File.join(directory, 'closed.json'), 'w')
        closed.close
        assert_unreadable_source(closed, 'a closed File')
        File.open(directory) { |on_directory| assert_unreadable_source(on_directory, 'a File opened on a directory') }
        assert_unreadable_source(FailingStream.new, 'an IO whose read raises IOError')
      end
    end
  end

  def test_NF_10_a_pathname_at_mode_000_is_a_configuration_error_without_a_cause
    with_unreadable_credentials do |path, _content|
      File.chmod(0o000, path)
      assert_unreadable_source(Pathname.new(path), 'a Pathname at mode 000')
    end
  end

  # N-c: a File with a path, and a non-IO object with to_path, are dumped as the path even if the file is gone.
  def test_NF_91_a_pathname_and_a_file_whose_file_is_deleted_before_the_dump_load_fail_once_and_recover
    with_env('GOOGLE_APPLICATION_CREDENTIALS', nil) do
      with_own_credentials_file do |path|
        content = File.read(path)
        notices = ''
        { 'Pathname' => Pathname.new(path), 'File' => File.open(path) }.each do |label, source|
          fcm = legacy(source)
          File.delete(path)
          round_trips(fcm).each do |format, loaded|
            assert_equal path, loaded.instance_variable_get(:@api_key), "#{label} #{format}"
            result = nil
            notices += capture_stderr { result = loaded.send_notification(%w[ok-1]) }
            assert_equal({ status: 'failed', response: 'Authentication Error!' }, result, "#{label} #{format}")
            File.write(path, content)
            assert_sends loaded
            File.delete(path)
          end
          File.write(path, content)
          source.close if source.respond_to?(:close)
        end
        assert_equal 1, notices.scan('was not given a service account').size, 'one notice in all'
      end
    end
  end

  def test_NF_91_an_object_built_from_a_tempfile_survives_yaml_and_marshal
    tempfile = Tempfile.new(['own_account', '.json'])
    tempfile.write(@emulator.account.to_json)
    tempfile.flush
    tempfile.rewind
    fcm = legacy(tempfile)
    round_trips(fcm).each do |format, loaded|
      assert_equal tempfile.path, loaded.instance_variable_get(:@api_key), format
      assert_sends loaded
    end
  ensure
    tempfile.close! if tempfile
  end

  # N-d: a loaded object says that its client is not built yet; "without credentials" is for a failed or missing one.
  def test_NF_91_inspect_of_a_loaded_object_says_so_before_its_client_is_built
    fcm = legacy(@emulator.account.to_h)
    round_trips(fcm).each do |format, loaded|
      assert_equal '#<NOTIFY_FCM client not built yet>', loaded.inspect, format
      assert_equal '#<NOTIFY_FCM client not built yet>', loaded.inspect, "#{format}: inspect builds nothing"
      assert_sends loaded
      assert_match(/\A#<NOTIFY_FCM project_id=test-project client_email=/, loaded.inspect, format)
    end
    with_env('GOOGLE_APPLICATION_CREDENTIALS', nil) do
      assert_equal '#<NOTIFY_FCM without credentials>', legacy('AAAAexample:legacy-server-key').inspect
    end
  end

  # A pipe and $stdin are streams even where they have a to_path ("<STDIN>" on Ruby 3.2 and later).
  def test_NF_91_a_stream_whose_to_path_does_not_name_a_file_cannot_be_dumped
    reader, writer = IO.pipe
    [reader, $stdin].each do |stream|
      fcm = legacy(StringIO.new(@emulator.account.to_json))
      fcm.instance_variable_set(:@api_key, stream)
      assert_raises(TypeError, stream.inspect) { Marshal.dump(fcm) }
      assert_raises(TypeError, stream.inspect) { YAML.dump(fcm) }
    end
  ensure
    [reader, writer].each { |pipe| pipe.close if pipe && !pipe.closed? }
  end

  def test_NF_91_a_subclass_encode_with_that_leaves_out_the_options_loads_and_sends
    EncodeOnlyFacade.default_options.replace(NOTIFY_FCM.default_options) # the endpoint of the emulator, as class-level options
    fcm = nil
    capture_stderr { fcm = EncodeOnlyFacade.new(@emulator.account.to_h) }
    fcm.body = 'B'
    loaded = capture_stderr_value { yaml_load(YAML.dump(fcm)) }
    refute loaded.instance_variable_defined?(:@options)
    assert_sends loaded
  ensure
    EncodeOnlyFacade.default_options.clear
  end

  # S-C: the names a 1.x subclass can own never collide with the facade's own variables and helpers.
  def own_names_facade(dry_run, client = 'acme-corp')
    fcm = nil
    capture_stderr { fcm = OwnNamesFacade.new(@emulator.account.to_h, NOTIFY_FCM.default_options.dup) }
    fcm.body = 'B'
    fcm.dry_run = dry_run
    fcm.client = client
    fcm
  end

  def assert_dry_run_state(fcm, dry_run, label)
    before = @emulator.messages.size
    assert_sends fcm
    assert_equal dry_run, @emulator.messages[before]['validate_only'] == true, "#{label}: validate_only"
    assert_equal dry_run, fcm.dry_run, "#{label}: the subclass keeps its own dry_run"
    assert_equal 'acme-corp', fcm.client, "#{label}: the subclass keeps its own client"
  end

  def test_NF_91_a_subclass_owning_client_dry_run_and_private_helpers_sends_correctly_and_keeps_its_state
    [true, false].each do |dry_run|
      fcm = own_names_facade(dry_run)
      assert_dry_run_state(fcm, dry_run, "built, dry_run=#{dry_run}")
      round_trips(own_names_facade(dry_run)).each do |format, loaded|
        assert_dry_run_state(loaded, dry_run, "#{format}, dry_run=#{dry_run}")
      end
    end
  end

  def test_NF_91_a_subclass_with_only_a_client_of_its_own_sends_through_the_facade_client
    fcm = own_names_facade(false, 'plain string')
    fcm.client = 'plain string'
    assert_sends fcm
    assert_equal 'plain string', fcm.client
  end

  PRIVATE_ALLOW_LIST = [:initialize].freeze

  def test_CC_60_every_instance_variable_and_private_method_the_facade_adds_carries_the_notify_fcm_prefix
    unprefixed = NOTIFY_FCM.private_instance_methods(false).reject { |name| name.to_s.start_with?('notify_fcm_') } - PRIVATE_ALLOW_LIST
    assert_empty unprefixed, 'private methods of NOTIFY_FCM without the notify_fcm_ prefix'
    one_x = [:@api_key, :@options] + [:body, :title, :icon, :sound, :vibrate, :color, :priority].map { |name| "@#{name}".to_sym }
    fcm = legacy(@emulator.account.to_h, dry_run: true)
    capture_stderr { fcm.send_notification(%w[ok-1]) }
    own = fcm.instance_variables - one_x
    refute_empty own, 'a dry run leaves the facade state in instance variables'
    assert_empty(own.reject { |name| name.to_s.start_with?('@notify_fcm_') }, 'instance variables without the prefix')
    assert_equal NOTIFY_FCM.const_get(:INTERNAL_VARIABLES).sort, own.sort
    assert(NOTIFY_FCM.const_get(:INTERNAL_VARIABLES).all? { |name| name.to_s.start_with?('@notify_fcm_') })
  end

  # NF-87: the accessors 2.0 adds keep prefixed variables and the default message_body reads those, never the methods.
  def test_NF_87_a_subclass_with_its_own_image_data_and_click_action_accessors_sends_only_1x_fields
    fcm = capture_stderr_value { OwnAccessorsFacade.new(@emulator.account.to_h, endpoint: @emulator.url, token_uri: @emulator.token_uri, ca_file: TestTls.ca_file) }
    fcm.body = 'B'
    fcm.data = { 'k' => 'v' }
    fcm.image = 'https://example.com/i.png'
    fcm.click_action = 'https://example.com/go'
    assert_sends fcm
    message = sent
    assert_equal({ 'body' => 'B' }, message['notification'])
    refute_includes message.keys, 'data'
    refute_includes message['webpush'].to_s, 'example.com'
  end

  def test_NF_87_the_added_accessors_are_sent_and_survive_yaml_and_marshal
    fcm = legacy(@emulator.account.to_h)
    fcm.image = 'https://example.com/i.png'
    fcm.data = { 'k' => 'v' }
    fcm.click_action = 'https://example.com/go'
    assert_equal [:@notify_fcm_click_action, :@notify_fcm_data, :@notify_fcm_image],
                 (fcm.instance_variables & [:@notify_fcm_image, :@notify_fcm_data, :@notify_fcm_click_action]).sort
    assert_sends fcm
    assert_equal 'https://example.com/i.png', sent['notification']['image']
    assert_equal({ 'k' => 'v' }, sent['data'])
    round_trips(fcm).each do |format, loaded|
      assert_equal ['https://example.com/i.png', { 'k' => 'v' }, 'https://example.com/go'],
                   [loaded.image, loaded.data, loaded.click_action], format
      assert_sends loaded
      assert_equal({ 'k' => 'v' }, sent['data'], format)
    end
  end

  def test_NF_87_a_1x_yaml_document_of_a_subclass_holding_data_loads_and_sends_without_it
    document = "--- !ruby/object:OwnAccessorsFacade\napi_key: #{LEGACY_KEY}\nbody: Old body\n" \
               "options:\n  :endpoint: #{@emulator.url}\n  :token_uri: #{@emulator.token_uri}\n  :ca_file: #{TestTls.ca_file}\n" \
               "data:\n  k: v\nimage: https://example.com/i.png\n"
    loaded = capture_stderr_value { yaml_load(document) }
    assert_equal({ 'k' => 'v' }, loaded.data)
    assert_sends loaded
    refute_includes sent.keys, 'data'
    assert_equal({ 'body' => 'Old body' }, sent['notification'])
  end

  def test_NF_91_dup_and_clone_keep_working
    fcm = legacy(@emulator.account.to_h)
    fcm.title = 'T'
    [fcm.dup, fcm.clone].each do |copy|
      assert_equal 'T', copy.title
      assert_sends copy
    end
  end

  def test_NF_87_the_added_readers_print_no_warning_before_a_value_is_set
    fcm = legacy(@emulator.account.to_h)
    values = nil
    output = capture_stderr do
      verbose = $VERBOSE
      $VERBOSE = true
      begin
        values = [fcm.image, fcm.data, fcm.click_action]
      ensure
        $VERBOSE = verbose
      end
    end
    assert_equal [nil, nil, nil], values
    assert_equal '', output
  end
end

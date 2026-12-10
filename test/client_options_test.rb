# frozen_string_literal: true

require_relative 'test_helper'

# Phase 2 options of NotifyFcm::Client: defaults (NF-50), proxy (NF-50), CA store (NF-56), fid target (NF-52).
class ClientOptionsTest < NotifyFcmTest
  MESSAGE = { 'notification' => { 'title' => 'T' } }.freeze

  def settings_of(client)
    [client.instance_variable_get(:@concurrency), client.instance_variable_get(:@policy).instance_variable_get(:@max_retries)]
  end

  def test_NF_50_defaults_are_32_workers_and_4_retries
    emulator = start_emulator
    client = NotifyFcm::Client.new(credentials: emulator.account.to_h, endpoint: emulator.url, ca_file: TestTls.ca_file)
    assert_equal [32, 4], settings_of(client)
    assert_equal [3, 0], settings_of(build_client(emulator, concurrency: 3, max_retries: 0))
  end

  # --- proxy ------------------------------------------------------------------------------------------------------

  # CONNECT requests per target "host:port".
  def connects(proxy)
    counts = Hash.new(0)
    proxy.requests.each { |request| counts[request.line.split(' ')[1]] += 1 }
    counts
  end

  def test_NF_50_a_proxy_carries_both_the_token_exchange_and_the_send_with_its_credentials
    emulator = start_emulator(token_server: true) # the token endpoint and FCM listen on different ports
    proxy = start_proxy
    client = build_client(emulator, proxy: proxy.url('user:p%40ss+w'))
    assert client.deliver('token' => 'ok-1').success?
    assert client.deliver_all(%w[ok-2 ok-3], MESSAGE).success?
    token_target = "127.0.0.1:#{URI(emulator.token_uri).port}"
    fcm_target = "127.0.0.1:#{URI(emulator.url).port}"
    refute_equal token_target, fcm_target
    counts = connects(proxy)
    assert_equal [token_target, fcm_target].sort, counts.keys.sort
    assert_equal 1, counts[token_target], 'the token exchange must go through the proxy'
    assert_operator counts[fcm_target], :>=, 2 # the deliver connection and at least one worker
    assert(proxy.requests.all? { |request| request.line.end_with?(' HTTP/1.1') && request.line.start_with?('CONNECT ') })
    expected = "Basic #{['user:p@ss+w'].pack('m0')}"
    assert(proxy.requests.all? { |request| request.headers['proxy-authorization'] == expected })
    assert_equal 1, emulator.token_requests.size
  end

  # A proxy that refuses CONNECT (407, 502) makes Net::HTTP raise Net::ProtocolError (NF-31).
  def test_NF_31_a_proxy_that_refuses_connect_is_a_transport_error_that_is_retried_and_reported
    ['407 Proxy Authentication Required', '502 Bad Gateway'].each do |status|
      emulator = start_emulator
      proxy = start_proxy(status)
      client = build_client(emulator, proxy: proxy.url('user:s3cr3t-pass'), max_retries: 1)
      error = assert_raises(NotifyFcm::TransportError, status) { client.deliver('token' => 'ok-1') }
      assert_kind_of Net::ProtocolError, error.original
      refute_includes error.message, 's3cr3t-pass'
      NotifyFcm::TokenCache.clear
      batch = client.deliver_all(%w[ok-1 ok-2], MESSAGE) # the token fetch of deliver_all is caught too
      assert_kind_of NotifyFcm::TransportError, batch.error
      assert_equal [nil, nil], batch.results
      assert_empty emulator.send_requests
      # With a token in hand the refused CONNECT is on the FCM leg: retried once, then reported.
      proxy = start_proxy(status)
      sender = build_client(emulator, credentials: nil, token_provider: lambda { 'a-token' }, project_id: emulator.project_id,
                                      proxy: proxy.url, max_retries: 1)
      assert_raises(NotifyFcm::TransportError) { sender.deliver('token' => 'ok-1') }
      assert_equal 2, proxy.requests.size
    end
  end

  def test_NF_50_a_proxy_without_credentials_and_proxy_false
    emulator = start_emulator
    proxy = start_proxy
    assert build_client(emulator, proxy: proxy.url).deliver('token' => 'ok-1').success?
    assert(proxy.requests.none? { |request| request.headers.key?('proxy-authorization') })
    before = proxy.requests.size
    NotifyFcm::TokenCache.clear
    assert build_client(emulator, proxy: false).deliver('token' => 'ok-2').success?
    assert_equal before, proxy.requests.size
  end

  # The Net::HTTP object a client's connections are built from, with no network traffic.
  def http_of(client)
    client.instance_variable_get(:@pool).take.send(:build_http)
  end

  def test_NF_50_proxy_false_switches_the_environment_proxy_off_and_nil_keeps_it
    emulator = start_emulator
    with_env('https_proxy', 'http://127.0.0.1:9') do
      with_env('HTTPS_PROXY', 'http://127.0.0.1:9') do
        default = http_of(build_client(emulator))
        assert default.proxy_from_env?, 'nil leaves the proxy of the environment in place'
        off = http_of(build_client(emulator, proxy: false))
        assert_nil off.proxy_address
        refute off.proxy_from_env?
        explicit = http_of(build_client(emulator, proxy: 'http://proxy.example:3128'))
        assert_equal ['proxy.example', 3128], [explicit.proxy_address, explicit.proxy_port]
        refute explicit.proxy_from_env?
      end
    end
  end

  def test_NF_50_proxy_arguments
    assert_equal [], NotifyFcm::Connection.proxy_arguments(nil)
    assert_equal [nil], NotifyFcm::Connection.proxy_arguments(false)
    assert_equal ['proxy.example', 3128, 'u', 'p w'], NotifyFcm::Connection.proxy_arguments('http://u:p%20w@proxy.example:3128')
    assert_equal ['proxy.example', 80, nil, nil], NotifyFcm::Connection.proxy_arguments('http://proxy.example')
  end

  def test_NF_50_an_unusable_proxy_is_a_configuration_error_that_does_not_echo_it
    emulator = start_emulator
    ['ftp://proxy.example:21', 'https://proxy.example:3128', 'http://', 'not a url', '', true, 3128, 'http://user:secret@/x',
     'http://user:secret@:80'].each do |proxy|
      error = assert_raises(NotifyFcm::ConfigurationError, proxy.inspect) { build_client(emulator, proxy: proxy) }
      refute_includes error.message, 'secret'
      assert_includes error.message, 'proxy'
    end
  end

  # --- CA store ---------------------------------------------------------------------------------------------------

  def test_NF_56_the_ca_file_is_read_once_at_construction
    emulator = start_emulator
    with_tempfile(File.read(TestTls.ca_file)) do |path|
      client = build_client(emulator, ca_file: path)
      File.delete(path)
      assert client.deliver('token' => 'ok-1').success?
      assert client.deliver_all(%w[ok-2 ok-3], MESSAGE).success?
    end
  end

  def test_NF_56_a_ca_path_directory_is_supported_alone_and_with_a_ca_file
    emulator = start_emulator
    options = { credentials: emulator.account.to_h, endpoint: emulator.url, token_uri: emulator.token_uri }
    alone = NotifyFcm::Client.new(**options.merge(ca_path: TestTls.ca_path))
    both = NotifyFcm::Client.new(**options.merge(ca_path: TestTls.ca_path, ca_file: TestTls.ca_file))
    assert alone.deliver('token' => 'ok-1').success?
    NotifyFcm::TokenCache.clear
    assert both.deliver('token' => 'ok-2').success?
  end

  def test_NF_56_without_the_private_ca_the_server_is_not_trusted
    emulator = start_emulator
    client = NotifyFcm::Client.new(credentials: emulator.account.to_h, endpoint: emulator.url,
                                   token_uri: emulator.token_uri, max_retries: 0)
    assert_raises(NotifyFcm::TransportError) { client.deliver('token' => 'ok-1') }
  end

  def test_NF_56_an_unreadable_ca_file_or_directory_is_a_configuration_error
    emulator = start_emulator
    with_tempfile("not a certificate\n") do |path|
      assert_raises(NotifyFcm::ConfigurationError) { build_client(emulator, ca_file: path) }
    end
    assert_raises(NotifyFcm::ConfigurationError) { build_client(emulator, ca_file: '/nonexistent/ca.pem') }
    assert_raises(NotifyFcm::ConfigurationError) { build_client(emulator, ca_file: nil, ca_path: '/nonexistent/ca-dir') }
    assert_raises(NotifyFcm::ConfigurationError) { build_client(emulator, ca_file: nil, ca_path: TestTls.ca_file) }
  end

  # A directory without read and search permission is a configuration error, wherever the process really cannot list
  # it; a process that can (root) gets a store.
  def test_NF_56_a_ca_path_directory_the_process_cannot_list_is_a_configuration_error
    emulator = start_emulator
    directory = Dir.mktmpdir('notify_fcm_noread')
    File.chmod(0o000, directory)
    listable = begin
      Dir.entries(directory)
      true
    rescue SystemCallError
      false
    end
    if listable
      assert_kind_of NotifyFcm::Client, build_client(emulator, ca_file: nil, ca_path: directory)
    else
      assert_raises(NotifyFcm::ConfigurationError) { build_client(emulator, ca_file: nil, ca_path: directory) }
    end
  ensure
    if directory
      File.chmod(0o700, directory)
      FileUtils.remove_entry(directory)
    end
  end

  # r-- without x: the names can be read but the certificates inside cannot be opened, so OpenSSL cannot use the
  # directory. Root can search every directory, so a root process gets a store.
  def test_NF_56_a_ca_path_directory_that_can_be_read_but_not_searched_is_a_configuration_error
    emulator = start_emulator
    directory = Dir.mktmpdir('notify_fcm_readonly')
    File.chmod(0o400, directory)
    if Process.uid.zero?
      assert_kind_of NotifyFcm::Client, build_client(emulator, ca_file: nil, ca_path: directory)
    else
      assert_raises(NotifyFcm::ConfigurationError) { build_client(emulator, ca_file: nil, ca_path: directory) }
    end
  ensure
    if directory
      File.chmod(0o700, directory)
      FileUtils.remove_entry(directory)
    end
  end

  # As root every directory is listable, so the rule is checked in a forked child that has dropped to the unprivileged
  # user "nobody" (65534); the child reports through its exit status.
  def test_NF_56_the_unlistable_ca_path_rule_holds_for_an_unprivileged_user
    skip 'only a root process can drop to another user' unless Process.respond_to?(:fork) && Process.uid.zero?
    base = Dir.mktmpdir('notify_fcm_nobody')
    File.chmod(0o755, base)
    { 0o000 => '---', 0o444 => 'r--' }.each do |mode, label|
      directory = File.join(base, "ca-#{label}")
      Dir.mkdir(directory, mode)
      pid = fork do
        outcome = begin
          drop_to_nobody
          begin
            NotifyFcm::Connection.build_store(nil, directory)
            1 # no error: the rule is broken
          rescue NotifyFcm::ConfigurationError
            0
          end
        rescue StandardError
          2
        end
        exit!(outcome)
      end
      assert_equal 0, bounded_wait(pid).exitstatus, "a #{label} directory is a configuration error for an unprivileged user"
    end
  ensure
    FileUtils.remove_entry(base) if base
  end

  def test_NF_56_a_directory_alone_builds_a_store_and_no_option_builds_none
    directory = Dir.mktmpdir('notify_fcm_empty')
    store = NotifyFcm::Connection.build_store(nil, directory)
    assert_kind_of OpenSSL::X509::Store, store
    assert_nil NotifyFcm::Connection.build_store(nil, nil)
  ensure
    FileUtils.remove_entry(directory) if directory
  end

  # The certificate stores that NOTIFY_FCM ends up with for its 1.x option names and its class-level methods.
  def facade_stores(ca_file, ca_path)
    emulator = start_emulator
    base = { endpoint: emulator.url, token_uri: emulator.token_uri }
    previous = NOTIFY_FCM.default_options.dup
    NOTIFY_FCM.ssl_ca_file(ca_file)
    NOTIFY_FCM.ssl_ca_path(ca_path)
    instances = []
    capture_stderr do
      instances << NOTIFY_FCM.new(emulator.account.to_h, base.merge(ssl_ca_file: ca_file))
      instances << NOTIFY_FCM.new(emulator.account.to_h, base.merge(ssl_ca_path: ca_path, ssl_ca_file: nil))
      instances << NOTIFY_FCM.new(emulator.account.to_h, base)
    end
    instances.map { |fcm| fcm.instance_variable_get(:@notify_fcm_client).instance_variable_get(:@connection_options)[:cert_store] }
  ensure
    NOTIFY_FCM.default_options.replace(previous)
  end

  # A store built from ca_file or ca_path must not trust the system CAs. SSL_CERT_FILE is where set_default_paths looks,
  # so a runtime-generated root placed there stands in for a system CA on every machine.
  def test_NF_56_the_store_trusts_exactly_the_given_ca_and_not_the_system_cas
    key = OpenSSL::PKey::RSA.new(2048)
    system_root = TestTls.certificate('/CN=notify_fcm pretend system root', key, nil, key) do |factory|
      [factory.create_extension('basicConstraints', 'CA:TRUE', true)]
    end
    with_tempfile(system_root.to_pem) do |path|
      with_env('SSL_CERT_FILE', path) do
        control = OpenSSL::X509::Store.new
        control.set_default_paths
        assert control.verify(system_root), 'the control store must see the pretend system root'
        [[TestTls.ca_file, nil], [nil, TestTls.ca_path], [TestTls.ca_file, TestTls.ca_path]].each do |file, directory|
          store = NotifyFcm::Connection.build_store(file, directory)
          refute store.verify(system_root), 'the system CAs must not be trusted'
        end
        assert NotifyFcm::Connection.build_store(TestTls.ca_file, nil).verify(TestTls.ca_cert)
        facade_stores(TestTls.ca_file, TestTls.ca_path).each do |store|
          refute store.verify(system_root), 'the facade must build the same store from ssl_ca_file and ssl_ca_path'
          assert store.verify(TestTls.ca_cert)
        end
      end
    end
  end

  # --- fid target -------------------------------------------------------------------------------------------------

  def test_NF_52_a_batch_can_be_sent_to_firebase_installation_ids
    emulator = start_emulator
    client = build_client(emulator)
    batch = client.deliver_all(%w[ok-1 unregistered-2 ok-3], MESSAGE, 'fid')
    assert_equal [true, false, true], batch.results.map(&:success?)
    assert_equal ['unregistered-2'], batch.invalid_tokens
    assert(emulator.messages.none? { |body| body['message'].key?('token') })
    assert_equal %w[ok-1 ok-3 unregistered-2], emulator.messages.map { |body| body['message']['fid'] }.sort
  end

  def test_NF_52_the_target_may_be_a_symbol_and_anything_else_raises_before_anything_is_sent
    emulator = start_emulator
    client = build_client(emulator)
    assert client.deliver_all(%w[ok-1], MESSAGE, :fid).success?
    assert client.deliver_all(%w[ok-2], MESSAGE, :token).success?
    assert_equal %w[fid token], emulator.messages.map { |body| (body['message'].keys & %w[fid token]).first }
    before = emulator.send_requests.size
    ['topic', :condition, nil, 'FID', 5].each do |target|
      assert_raises(ArgumentError, target.inspect) { client.deliver_all(%w[ok-3], MESSAGE, target) }
    end
    assert_equal before, emulator.send_requests.size
  end
end

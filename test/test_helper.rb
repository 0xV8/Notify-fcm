# frozen_string_literal: true

# Shared setup: optional coverage (COVERAGE=1) and warnings (WARNINGS_GATE=1) gates, a minitest 4.3 -> 6.0 shim
# and a base test class. Coverage must start before the library is loaded.
LIB_DIR = File.expand_path('../lib', __dir__) + File::SEPARATOR

if ENV['COVERAGE']
  require 'simplecov'
  SimpleCov.start do
    enable_coverage :branch
    track_files 'lib/**/*.rb'
    add_filter '/test/'
    minimum_coverage line: 100, branch: 100
  end
end

if ENV['WARNINGS_GATE']
  # Records every Ruby warning that mentions a lib/ file; DEPRECATION notices that the gem prints on purpose are fine.
  unless defined?(::Warning) && ::Warning.respond_to?(:warn)
    abort 'warnings gate: this Ruby has no Warning.warn to hook (it exists from Ruby 2.4), so WARNINGS_GATE=1 cannot check anything'
  end

  module WarningsGate
    RECORDED = []
    PROBE = "warnings gate probe\n"
    @probed = false

    class << self
      attr_accessor :probed
    end

    # Before Ruby 2.7 an empty **options would reach Warning.warn as an extra Hash argument.
    def warn(message, **options)
      return WarningsGate.probed = true if message == PROBE
      RECORDED << message if message.include?(LIB_DIR) && !message.include?('DEPRECATION:')
      options.empty? ? super(message) : super(message, **options)
    end
  end
  Warning.extend(WarningsGate)
  # Registered before minitest/autorun, so it runs after the tests have finished. A test that replaced Warning.warn
  # without chaining to the recorder would blind the gate, so the recorder must still be reached (CC-23).
  at_exit do
    Warning.warn(WarningsGate::PROBE)
    unless WarningsGate.probed
      $stderr.puts 'warnings gate: its recorder is no longer installed (a test replaced Warning.warn without chaining)'
      exit 1
    end
    unless WarningsGate::RECORDED.empty?
      $stderr.puts "warnings gate: #{WarningsGate::RECORDED.size} warning(s) from lib/"
      exit 1
    end
  end
end

$LOAD_PATH.unshift(LIB_DIR)
require 'minitest/autorun'

# minitest 4.x (Ruby 2.0, 2.1) has no Minitest::Test.
unless defined?(Minitest::Test)
  Object.const_set(:Minitest, Object.const_get(:MiniTest)) unless defined?(Minitest)
  Minitest.const_set(:Test, Minitest::Unit::TestCase)
end

require 'notify_fcm'
require 'rbconfig'
require 'stringio'
require 'tempfile'
Dir[File.expand_path('support/*.rb', __dir__)].sort.each { |file| require file }

# Helpers shared by the test classes.
module TestHelpers
  WAIT_SECONDS = 20

  # Every wait in a test is bounded (CC-71): a thread that never finishes fails its test instead of hanging the run.
  def join_all(threads, seconds = WAIT_SECONDS)
    threads.each do |thread|
      next if thread.join(seconds)
      thread.kill
      flunk "a thread did not finish within #{seconds} s"
    end
  end

  def values_of(threads, seconds = WAIT_SECONDS)
    join_all(threads, seconds)
    threads.map(&:value)
  end

  # The batch worker threads that are alive.
  def worker_threads
    Thread.list.select { |thread| (thread.backtrace || []).any? { |line| line =~ /notify_fcm\/client\.rb.*work/ } }
  end

  # Polls until the block is true; fails the test after +seconds+.
  def wait_until(seconds = WAIT_SECONDS)
    deadline = Time.now + seconds
    Thread.pass until yield || Time.now > deadline
    assert yield, "condition not reached within #{seconds} s"
  end

  def bounded_pop(queue, seconds = WAIT_SECONDS)
    Timeout.timeout(seconds) { queue.pop }
  end

  def bounded_wait(pid, seconds = WAIT_SECONDS)
    deadline = Time.now + seconds
    loop do
      return $? if Process.wait(pid, Process::WNOHANG)
      if Time.now > deadline
        Process.kill('KILL', pid)
        Process.wait(pid)
        flunk "process #{pid} did not finish within #{seconds} s"
      end
      Thread.pass
    end
  end

  def emulators
    @emulators ||= []
  end

  def servers
    @servers ||= []
  end

  def proxies
    @proxies ||= []
  end

  def cleanup_servers
    (emulators.map(&:server) + servers).each(&:stop)
    proxies.each(&:stop)
  end

  def start_proxy(refuse = nil)
    proxy = ConnectProxy.new(refuse)
    proxies << proxy
    proxy
  end

  # Runs the block with Ruby's deprecation warnings switched on or off, the way NF-88 reads them.
  def with_deprecation_warnings(enabled)
    settable = defined?(::Warning) && ::Warning.respond_to?(:[]=)
    previous = settable ? ::Warning[:deprecated] : $VERBOSE
    settable ? (::Warning[:deprecated] = enabled) : ($VERBOSE = enabled)
    yield
  ensure
    settable ? (::Warning[:deprecated] = previous) : ($VERBOSE = previous)
  end

  def account
    @account ||= TestServiceAccount.new
  end

  def start_emulator(options = {})
    emulator = GoogleEmulator.new(options.fetch(:account, account), options)
    emulators << emulator
    emulator
  end

  def start_server(&handler)
    server = TestServer.new(TestTls.server_context, &handler)
    servers << server
    server
  end

  # Client options that point at the emulator, with short retry delays.
  def client_options(emulator, overrides = {})
    { credentials: emulator.account.to_h, endpoint: emulator.url, token_uri: emulator.token_uri,
      ca_file: TestTls.ca_file, retry_base_delay: 0.01, max_retry_delay: 0.05 }.merge(overrides)
  end

  def build_client(emulator, overrides = {})
    NotifyFcm::Client.new(**client_options(emulator, overrides))
  end

  # Runs the block with $stderr captured; returns what was written.
  # On Ruby 2.1 and 2.2 the standard library's openssl extension leaves @npn_protocols and @npn_select_cb unset and
  # SSLContext#setup reads them, so every TLS connection (the client's and the test server's) prints this warning under
  # ruby -w, from net/http.rb and openssl/ssl.rb. $stderr is swapped here, so the lines would land in the capture:
  # exactly those lines are dropped, every other line stays. The match is anchored to the standard library's own files,
  # so a line from lib/ (or one glued to other output) with the same text is kept.
  STDLIB_NPN_WARNING =
    %r{\A#{Regexp.escape(RbConfig::CONFIG['rubylibdir'])}/(?:net/http|openssl/ssl)\.rb:\d+: warning: instance variable @npn_(?:protocols|select_cb) not initialized\z}

  def capture_stderr
    original = $stderr
    $stderr = StringIO.new
    yield
    $stderr.string.lines.reject { |line| line.chomp =~ STDLIB_NPN_WARNING }.join
  ensure
    $stderr = original
  end

  # Yields the path of a temporary file holding +content+.
  # For a forked child of a root test process: drops root's supplementary groups, then the group and the user, to
  # "nobody" (65534). Raises when a supplementary group is left.
  def drop_to_nobody
    Process.groups = []
    Process::GID.change_privilege(65_534)
    Process::UID.change_privilege(65_534)
    raise 'supplementary groups are left after the privilege drop' unless Process.groups.empty?
  end

  def with_tempfile(content)
    file = Tempfile.new(['notify_fcm', '.json'])
    file.write(content)
    file.flush
    yield file.path
  ensure
    file.close! if file
  end

  def with_env(name, value)
    previous = ENV[name]
    ENV[name] = value
    yield
  ensure
    ENV[name] = previous
  end
end

# Base class: every test starts with an empty token cache and fresh deprecation state.
class NotifyFcmTest < Minitest::Test
  include TestHelpers

  def before_setup
    super
    NotifyFcm::TokenCache.clear
    NotifyFcm::Deprecation.reset!
  end

  def after_teardown
    cleanup_servers
    super
    assert_empty((emulators.map(&:server) + servers).flat_map(&:errors), 'a test server handler raised')
  end
end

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
  module WarningsGate
    RECORDED = []

    def warn(message, **options)
      RECORDED << message if message.include?(LIB_DIR) && !message.include?('DEPRECATION:')
      super
    end
  end
  Warning.extend(WarningsGate)
  # Registered before minitest/autorun, so it runs after the tests have finished.
  at_exit do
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
require 'stringio'
require 'tempfile'
Dir[File.expand_path('support/*.rb', __dir__)].sort.each { |file| require file }

# Helpers shared by the test classes.
module TestHelpers
  def emulators
    @emulators ||= []
  end

  def servers
    @servers ||= []
  end

  def cleanup_servers
    (emulators.map(&:server) + servers).each(&:stop)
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
  def capture_stderr
    original = $stderr
    $stderr = StringIO.new
    yield
    $stderr.string
  ensure
    $stderr = original
  end

  # Yields the path of a temporary file holding +content+.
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

# frozen_string_literal: true

require_relative 'test_helper'

# NF-55: Client#deliver keeps connections alive. Reuse is proved by counting the connections the emulator saw.
class ConnectionReuseTest < NotifyFcmTest
  MESSAGE = { 'notification' => { 'title' => 'T' } }.freeze

  def setup_client(overrides = {})
    @emulator = start_emulator
    @client = build_client(@emulator, { max_retries: 0 }.merge(overrides))
  end

  def deliver(token)
    @client.deliver(MESSAGE.merge('token' => token))
  end

  # The connection of each send, in arrival order.
  def connection_ids
    @emulator.send_requests.map(&:connection)
  end

  def test_NF_55_sequential_delivers_share_one_connection
    setup_client
    5.times { |index| assert deliver("ok-#{index}").success? }
    assert_equal 1, connection_ids.uniq.size
    assert_equal 5, connection_ids.size
    assert_equal 1, @emulator.token_requests.size
  end

  def test_NF_55_a_transport_error_is_retried_on_a_new_connection
    setup_client(max_retries: 1)
    @emulator.script('retry-1', [:hangup])
    assert deliver('retry-1').success?
    assert_equal 2, connection_ids.uniq.size
  end

  def test_NF_55_a_transport_error_closes_every_idle_connection
    setup_client(concurrency: 2)
    @emulator.hold_until(2) # both requests are in flight together, so each needs a connection of its own
    threads = %w[hold-1 hold-2].map { |token| Thread.new { deliver(token) } }
    join_all(threads)
    assert_equal 2, connection_ids.uniq.size
    assert_raises(NotifyFcm::TransportError) { deliver('hangup-3') } # takes one idle connection, flushes the other
    assert deliver('ok-4').success?
    assert_equal 3, connection_ids.uniq.size, 'the idle connection that was left over must have been closed'
  end

  def test_NF_55_a_timeout_closes_the_connection
    setup_client(read_timeout: 0.2)
    assert deliver('ok-1').success?
    @emulator.slow_seconds = 0.6
    assert_raises(NotifyFcm::TransportError) { deliver('slow-2') }
    @emulator.slow_seconds = 0
    assert deliver('ok-3').success?
    assert_equal 3, connection_ids.size
    assert_equal 2, connection_ids.uniq.size
    refute_equal connection_ids[1], connection_ids[2]
  end

  def test_NF_55_connection_close_in_the_response_ends_the_connection
    setup_client
    assert deliver('close_header-1').success?
    assert deliver('ok-2').success?
    assert deliver('ok-3').success?
    assert_equal [false, true], [connection_ids[0] == connection_ids[1], connection_ids[1] == connection_ids[2]]
  end

  def test_NF_55_a_token_failure_does_not_close_a_healthy_idle_connection
    emulator = start_emulator
    real = NotifyFcm::TokenProvider::ServiceAccount.new(NotifyFcm::Credentials.load(emulator.account.to_h, emulator.token_uri),
                                                         cert_store: TestTls.cert_store, open_timeout: 2, read_timeout: 2)
    failing = false
    provider = lambda do
      raise NotifyFcm::AuthenticationError, 'token endpoint is down' if failing
      real.access_token
    end
    client = NotifyFcm::Client.new(token_provider: provider, project_id: emulator.project_id, endpoint: emulator.url,
                                   ca_file: TestTls.ca_file)
    assert client.deliver(MESSAGE.merge('token' => 'ok-1')).success?
    failing = true
    assert_raises(NotifyFcm::AuthenticationError) { client.deliver(MESSAGE.merge('token' => 'ok-2')) }
    assert_equal 1, client.instance_variable_get(:@pool).idle_count
    failing = false
    assert client.deliver(MESSAGE.merge('token' => 'ok-3')).success?
    assert_equal 1, emulator.send_requests.map(&:connection).uniq.size, 'the idle connection was kept and reused'
  end

  def test_NF_55_a_failed_authentication_does_not_keep_the_connection
    setup_client
    assert_raises(NotifyFcm::AuthenticationError) { deliver('permission_denied-1') }
    assert deliver('ok-2').success?
    refute_equal connection_ids[0], connection_ids[1]
  end

  def test_NF_55_close_closes_the_idle_connections_and_the_client_stays_usable
    setup_client
    assert deliver('ok-1').success?
    @client.close
    @client.close
    assert deliver('ok-2').success?
    assert_equal 2, connection_ids.uniq.size
  end

  def test_NF_55_concurrent_delivers_use_connections_independently
    setup_client(concurrency: 4)
    @emulator.hold_until(4)
    join_all(Array.new(4) { |index| Thread.new { deliver("hold-#{index}") } })
    assert_equal 4, connection_ids.uniq.size
    4.times { |index| deliver("ok-#{index}") }
    assert_equal 4, connection_ids.uniq.size, 'the idle connections are reused'
  end

  def test_NF_55_a_child_process_opens_its_own_connection_and_leaves_the_parents_alone
    setup_client
    assert deliver('ok-1').success?
    pid = fork do
      outcome = begin
        deliver('ok-child').success? ? 0 : 1
      rescue StandardError
        2
      end
      exit!(outcome)
    end
    assert_equal 0, bounded_wait(pid).exitstatus
    assert deliver('ok-2').success?, 'the parent connection must still be usable'
    ids = connection_ids
    assert_equal 3, ids.size
    assert_equal ids[0], ids[2]
    refute_equal ids[0], ids[1]
  end

  # --- the pool on its own ---------------------------------------------------------------------------------------

  def pool(limit, idle_seconds = 30, process_id = nil, clock = nil)
    @emulator ||= start_emulator
    factory = lambda do
      NotifyFcm::Connection.new(@emulator.url, cert_store: TestTls.cert_store, open_timeout: 2, read_timeout: 2)
    end
    arguments = [limit, idle_seconds, factory]
    arguments += [process_id, clock] if process_id
    NotifyFcm::ConnectionPool.new(*arguments)
  end

  # A connection that has really been used, so that closing it is observable.
  def used(connection)
    headers = { 'Authorization' => 'Bearer none', 'Content-Type' => 'application/json' }
    connection.post("/v1/projects/#{@emulator.project_id}/messages:send", headers, '{"message":{"token":"ok-1"}}')
    connection
  end

  def test_NF_55_the_pool_keeps_at_most_limit_idle_connections_and_closes_the_oldest
    pool = pool(2)
    first, second, third = Array.new(3) { used(pool.take) }
    [first, second, third].each { |connection| pool.give(connection) }
    assert_equal 2, pool.idle_count
    assert_same third, pool.take
    assert_same second, pool.take
    refute_includes [first, second, third], pool.take
  end

  def test_NF_55_an_idle_connection_is_reused_only_within_the_idle_limit
    now = Time.at(1_000_000)
    pool = pool(4, 30, lambda { Process.pid }, lambda { now })
    connection = used(pool.take)
    pool.give(connection)
    now += 29
    assert_same connection, pool.take
    pool.give(connection)
    now += 31
    refute_same connection, pool.take
    assert_equal 0, pool.idle_count
  end

  def test_NF_55_flush_closes_every_idle_connection_and_the_pool_stays_usable
    pool = pool(4)
    connection = used(pool.take)
    pool.give(connection)
    pool.flush
    assert_equal 0, pool.idle_count
    refute_same connection, pool.take
  end

  def test_NF_55_connections_of_another_process_are_dropped_not_closed
    owner = Process.pid
    pool = pool(4, 30, lambda { owner }, lambda { Time.now })
    connection = used(pool.take)
    pool.give(connection)
    owner += 1 # what a forked child sees
    assert_equal 0, pool.idle_count
    refute_same connection, pool.take
    used(connection) # the parent's TLS connection must still be open: a closed one would reconnect
    assert_equal 1, connection_ids.uniq.size, 'the dropped connection was shut down'
    pool.flush
    owner += 1
    assert_equal 0, pool.idle_count
  end

  # Stands in for a connection whose close blocks on the network.
  class SlowClose
    attr_reader :entered

    def initialize
      @entered = Queue.new
      @release = Queue.new
    end

    def close
      @entered << true
      Timeout.timeout(TestHelpers::WAIT_SECONDS) { @release.pop }
    end

    def release
      @release << true
    end
  end

  def test_NF_55_closing_stale_connections_in_take_does_not_hold_the_mutex
    now = Time.at(1_000_000)
    pool = pool(2, 30, lambda { Process.pid }, lambda { now })
    slow = SlowClose.new
    pool.give(slow)
    now += 31
    taker = Thread.new { pool.take }
    bounded_pop(slow.entered) # take is now closing the stale connection
    assert Thread.new { pool.idle_count }.join(2), 'idle_count must not wait for take to close a stale connection'
    slow.release
    join_all([taker])
  end

  def test_NF_55_the_pool_never_holds_its_mutex_while_a_connection_closes
    pool = pool(1)
    slow = SlowClose.new
    pool.give(slow)
    closer = Thread.new { pool.flush }
    bounded_pop(slow.entered) # flush is now inside close
    finished = Thread.new { pool.give(pool.take) }
    assert finished.join(2), 'take and give must not wait for a close in progress'
    slow.release
    join_all([closer])
    pool.give(slow)
    surplus = Thread.new { pool.give(NotifyFcm::Connection.new(@emulator.url)) } # evicts the slow one
    bounded_pop(slow.entered)
    assert Thread.new { pool.idle_count }.join(2), 'idle_count must not wait for a close in progress'
    slow.release
    join_all([surplus])
  end
end

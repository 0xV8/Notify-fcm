# frozen_string_literal: true

module NotifyFcm
  # Idle keep-alive connections for Client#deliver (NF-55). At most +limit+ connections are kept, one is reused only
  # within +idle_seconds+ of its last use, and the idle connections belong to the process that opened them: a forked
  # child drops the parent's without using or shutting them down. The Mutex guards the list only; connections are
  # closed (network I/O) after it is released.
  class ConnectionPool
    Entry = Struct.new(:connection, :used_at)

    CURRENT_PROCESS = lambda { Process.pid }
    CURRENT_TIME = lambda { Time.now }

    # +factory+ returns a new Connection; +process_id+ and +clock+ are lambdas that tests can replace.
    def initialize(limit, idle_seconds, factory, process_id = CURRENT_PROCESS, clock = CURRENT_TIME)
      @limit = limit
      @idle_seconds = idle_seconds
      @factory = factory
      @process_id = process_id
      @clock = clock
      @owner = process_id.call
      @lock = Mutex.new
      @idle = []
    end

    # An idle connection that is still fresh, or a new one.
    def take
      stale = []
      entry = nil
      @lock.synchronize do
        adopt
        now = @clock.call
        stale, @idle = @idle.partition { |candidate| now - candidate.used_at > @idle_seconds }
        entry = @idle.pop
      end
      stale.each { |candidate| candidate.connection.close }
      entry ? entry.connection : @factory.call
    end

    # Keeps +connection+ for reuse; the oldest idle connection is closed when there are more than the limit.
    def give(connection)
      surplus = nil
      @lock.synchronize do
        adopt
        @idle << Entry.new(connection, @clock.call)
        surplus = @idle.shift if @idle.size > @limit
      end
      surplus.connection.close if surplus
    end

    # Closes every idle connection of this process (the pool stays usable).
    def flush
      entries = nil
      @lock.synchronize do
        adopt
        entries = @idle
        @idle = []
      end
      entries.each { |entry| entry.connection.close }
    end

    def idle_count
      @lock.synchronize { adopt; @idle.size }
    end

    private

    # Called with the lock held: connections opened by another process are forgotten, never closed here.
    def adopt
      current = @process_id.call
      return if current == @owner
      @owner = current
      @idle = []
    end
  end
end

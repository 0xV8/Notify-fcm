# frozen_string_literal: true

module NotifyFcm
  # Process-wide access-token cache. The mutex guards only the Hash; callers do their network I/O outside it,
  # so two concurrent misses may both exchange a token.
  module TokenCache
    Entry = Struct.new(:token, :fresh_until)
    LOCK = Mutex.new
    MAX_MARGIN = 300
    @entries = {}

    # The cached token, or nil when absent or inside the refresh margin.
    def self.fetch(key, now = Time.now)
      entry = LOCK.synchronize { @entries[key] }
      entry.token if entry && now < entry.fresh_until
    end

    def self.store(key, token, expires_in, now = Time.now)
      margin = [MAX_MARGIN, expires_in / 2].min
      entry = Entry.new(token, now + expires_in - margin)
      LOCK.synchronize { @entries[key] = entry }
      token
    end

    # Removes the entry only while it still holds +token+ (another thread may already have refreshed it).
    def self.invalidate(key, token)
      LOCK.synchronize do
        entry = @entries[key]
        @entries.delete(key) if entry && entry.token == token
      end
    end

    # Internal: for tests.
    def self.clear
      LOCK.synchronize { @entries = {} }
    end
  end
end

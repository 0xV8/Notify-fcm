# frozen_string_literal: true

module NotifyFcm
  # Thread-safe warnings written to stderr. +warn_once+ prints a given key once per process.
  module Deprecation
    LOCK = Mutex.new
    @seen = {}

    def self.warn_once(key, message)
      first = LOCK.synchronize do
        fresh = !@seen.key?(key)
        @seen[key] = true
        fresh
      end
      Kernel.warn(message) if first
    end

    def self.warn(message)
      Kernel.warn(message)
    end

    # For tests.
    def self.reset!
      LOCK.synchronize { @seen = {} }
    end
  end
end

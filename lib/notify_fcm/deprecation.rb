# frozen_string_literal: true

module NotifyFcm
  # Thread-safe warnings, all written through Kernel#warn so that $VERBOSE = nil silences them and Warning.warn hooks
  # see them. +notice+ prints an operational notice once per process and key; +deprecate+ does the same for a
  # deprecation, and only while Ruby's own deprecation warnings are enabled.
  module Deprecation
    LOCK = Mutex.new
    NOTICE_PREFIX = '[notify_fcm] NOTICE: '
    @seen = {}

    # Ruby's rule for its own deprecations: Warning[:deprecated] where Warning.[] exists (the Warning module itself
    # is missing before Ruby 2.4), else $VERBOSE.
    def self.enabled?
      has_flag = defined?(::Warning) && ::Warning.respond_to?(:[])
      (has_flag && ::Warning[:deprecated]) || (!has_flag && $VERBOSE) || false
    end

    def self.deprecate(key, message)
      warn_once(key, message) if enabled?
    end

    def self.notice(key, message)
      warn_once(key, "#{NOTICE_PREFIX}#{message}")
    end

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

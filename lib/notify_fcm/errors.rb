# frozen_string_literal: true

module NotifyFcm
  class Error < StandardError
    # The lower-level exception this error was built from, when there is one.
    attr_reader :original

    def initialize(message = nil, original = nil)
      super(message)
      @original = original
    end
  end

  class ConfigurationError < Error; end

  # Raised for a legacy FCM server key, which Google no longer accepts.
  class LegacyApiKeyError < ConfigurationError; end

  class InvalidMessageError < Error; end

  # A top-level data key that FCM reserves.
  class ReservedDataKeyError < InvalidMessageError; end
  class AuthenticationError < Error; end

  # +status+ is the HTTP status when the response status line had been read before the failure, else nil.
  class TransportError < Error
    attr_reader :status

    def initialize(message = nil, original = nil, status = nil)
      super(message, original)
      @status = status
    end
  end

  # A batch that was stopped by an FCM response; +result+ is that response.
  class RequestError < Error
    attr_reader :result

    def initialize(message = nil, result = nil)
      super(message)
      @result = result
    end
  end
end

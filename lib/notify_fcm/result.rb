# frozen_string_literal: true

module NotifyFcm
  # One FCM HTTP response. Every response, successful or not, becomes a Result.
  class Result
    TOKEN_TARGETS = %w[token fid].freeze
    INVALID_TOKEN_TEXT = 'The registration token is not a valid FCM registration token'
    BAD_REQUEST = 'type.googleapis.com/google.rpc.BadRequest'
    # FCM asks for at least a minute between quota-exceeded retries.
    QUOTA_RETRY_AFTER = 60

    attr_reader :status, :name, :error_status, :error_message, :retry_after, :raw

    # +headers+ has lower-case names; +target_type+/+target+ describe what the message was addressed to. +secrets+ (the
    # access token sent) are replaced with [FILTERED] in every String of the parsed answer, keys included, so an
    # echo of them (also one the server escaped in its JSON) never reaches a field (NF-13).
    def initialize(status, body, headers, target_type, target, secrets = [])
      @status = status
      @target_type = target_type
      @target = target
      @raw = self.class.filter_document(NotifyFcm.parse_json_object(body), secrets)
      document = @raw || {}
      error = document['error']
      error = {} unless error.is_a?(Hash)
      @name = text_or_nil(document['name'])
      @error_status = text_or_nil(error['status'])
      @error_message = text_or_nil(error['message'])
      details = error['details']
      @fcm_code = fcm_code(details)
      @bad_request = detail_of_type?(details, BAD_REQUEST)
      @retry_after = retry_after_for(self.class.parse_retry_after(headers['retry-after']))
    end

    # Seconds from a Retry-After value (delta-seconds or HTTP-date), or nil.
    def self.parse_retry_after(value)
      return nil if value.nil?
      return value.to_i if value =~ /\A\s*\d+\s*\z/
      date = begin
        Time.httpdate(value)
      rescue ArgumentError
        nil
      end
      date && [(date - Time.now).ceil, 0].max
    end

    # A copy of a parsed JSON value in which every String, Hash keys included, at any depth, is made valid UTF-8 (an
    # escaped lone surrogate decodes to invalid UTF-8, NF-31) and has +secrets+ replaced.
    def self.filter_document(value, secrets)
      case value
      when String then NotifyFcm.filter_secrets(NotifyFcm.utf8_text(value), secrets)
      when Array then value.map { |item| filter_document(item, secrets) }
      when Hash
        value.inject({}) { |copy, (key, item)| copy.merge!(filter_document(key, secrets) => filter_document(item, secrets)) }
      else value
      end
    end

    def success?
      status == 200
    end

    def message_id
      name && name.sub(%r{\A.*/}, '')
    end

    # FcmError code, else the google.rpc status, else "HTTP_<status>"; nil for a success.
    def error_code
      return nil if success?
      @fcm_code || @error_status || "HTTP_#{status}"
    end

    def retryable?
      status == 429 || (500..599).cover?(status)
    end

    # True when the message carried an FcmError detail (an FCM-level error, as opposed to a Google front-end one).
    def fcm_error?
      !@fcm_code.nil?
    end

    # 401 UNAUTHENTICATED from Google's front end: the OAuth access token was rejected.
    def unauthenticated?
      status == 401 && @error_status == 'UNAUTHENTICATED' && !fcm_error?
    end

    def permission_denied?
      status == 403 && @error_status == 'PERMISSION_DENIED' && !fcm_error?
    end

    # Never prints the response (it can echo request data).
    def inspect
      "#<#{self.class} status=#{status} error_code=#{error_code.inspect}>"
    end

    # True only when FCM says the device token itself is unusable, so callers may delete it. A payload error
    # (other INVALID_ARGUMENT) is never reported as an invalid token.
    def invalid_token?
      return false unless TOKEN_TARGETS.include?(@target_type)
      code = error_code
      code == 'UNREGISTERED' ||
        (code == 'INVALID_ARGUMENT' && !@bad_request && @error_message.to_s.start_with?(INVALID_TOKEN_TEXT))
    end

    # The device token or installation id the message was sent to; nil for topics and conditions.
    def token
      TOKEN_TARGETS.include?(@target_type) ? @target : nil
    end

    private

    def text_or_nil(value)
      value if value.is_a?(String)
    end

    def retry_after_for(seconds)
      @fcm_code == 'QUOTA_EXCEEDED' ? [seconds.to_i, QUOTA_RETRY_AFTER].max : seconds
    end

    def detail_of_type?(details, type)
      details.is_a?(Array) && details.any? { |item| item.is_a?(Hash) && item['@type'] == type }
    end

    def fcm_code(details)
      return nil unless details.is_a?(Array)
      detail = details.find do |item|
        item.is_a?(Hash) && item['@type'].to_s.end_with?('FcmError') && item['errorCode'].is_a?(String)
      end
      detail && detail['errorCode']
    end
  end

  # Outcome of Client#deliver_all. +results+ lines up with the tokens; nil means "not attempted".
  class BatchResult
    attr_reader :results, :error

    def initialize(tokens, results, error)
      @tokens = tokens
      @results = results
      @error = error
    end

    def pending_tokens
      @results.each_index.select { |index| @results[index].nil? }.map { |index| @tokens[index] }
    end

    # Tokens to send again later: those never attempted and those whose Result is retryable, in input order.
    def retry_tokens
      @tokens.each_index.select { |index| @results[index].nil? || @results[index].retryable? }.map { |index| @tokens[index] }
    end

    def inspect
      "#<#{self.class} tokens=#{@tokens.size} success=#{success_count} failure=#{failure_count} error=#{@error.class}>"
    end

    def complete?
      @error.nil?
    end

    def success?
      complete? && @results.all? { |result| result && result.success? }
    end

    def success_count
      @results.compact.count(&:success?)
    end

    def failure_count
      @results.compact.count { |result| !result.success? }
    end

    def invalid_tokens
      @results.compact.select(&:invalid_token?).map(&:token)
    end
  end
end

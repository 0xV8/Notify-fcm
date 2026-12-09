# frozen_string_literal: true

module NotifyFcm
  # A validated copy of an FCM v1 +message+ Hash. The caller's Hash is never mutated.
  class Message
    TARGETS = %w[token fid topic condition].freeze
    TOPIC_FORMAT = /\A[a-zA-Z0-9\-_.~%]+\z/
    TOPIC_PREFIX = %r{\A/topics/}

    # [type, value] of the single target, available after #single!.
    attr_reader :target

    # A UTF-8 copy of +text+ (binary input is reinterpreted, other encodings converted), or nil when it is not valid.
    def self.normalize_text(text)
      converted = begin
        text.encoding == Encoding::ASCII_8BIT ? text.dup.force_encoding(Encoding::UTF_8) : text.encode(Encoding::UTF_8)
      rescue EncodingError
        nil
      end
      converted && converted.valid_encoding? ? converted : nil
    end

    def initialize(input)
      raise InvalidMessageError, 'message must be a Hash' unless input.is_a?(Hash)
      @invalid_text = false
      @fields = deep_copy(input)
      raise InvalidMessageError, 'message text must be valid UTF-8' if @invalid_text
      @target = nil
      validate_data
      validate_android
    end

    # Requires exactly one target (deliver).
    def single!
      present = TARGETS.select { |type| @fields.key?(type) }
      raise InvalidMessageError, "message needs exactly one of #{TARGETS.join(', ')}" unless present.size == 1
      type = present.first
      value = @fields[type]
      raise InvalidMessageError, "#{type} must be a non-empty String" unless value.is_a?(String) && !value.empty?
      @fields['topic'] = normalize_topic(value) if type == 'topic'
      @target = [type, @fields[type]]
      self
    end

    # Requires no target (deliver_all), and checks that the message can be serialised.
    def batch!
      raise InvalidMessageError, "message must not contain #{TARGETS.join(', ')} for deliver_all" if TARGETS.any? { |type| @fields.key?(type) }
      envelope(false, 'placeholder')
      self
    end

    # The request body JSON; +token+ is added as the target for batches.
    def envelope(validate_only, token = nil)
      fields = token.nil? ? @fields : @fields.merge('token' => token)
      body = { 'message' => fields }
      body['validate_only'] = true if validate_only
      json = begin
        JSON.generate(body)
      rescue JSON::JSONError, EncodingError
        nil
      end
      raise InvalidMessageError, 'message cannot be serialised to JSON' if json.nil?
      json
    end

    private

    def deep_copy(value)
      case value
      when Hash
        copy = {}
        value.each { |name, item| copy[utf8(name.to_s)] = deep_copy(item) }
        copy
      when Array then value.map { |item| deep_copy(item) }
      when String then utf8(value)
      else value
      end
    end

    # Every String of the copy is UTF-8, so the result does not depend on whether the installed json validates
    # text. Invalid text is flagged and reported by the constructor, outside any rescue block (no cause).
    def utf8(text)
      converted = Message.normalize_text(text)
      @invalid_text = true if converted.nil?
      converted || text.dup
    end

    def validate_data
      data = @fields['data']
      return if data.nil?
      valid = data.is_a?(Hash) && data.values.all? { |item| item.is_a?(String) }
      raise InvalidMessageError, 'data must be a Hash whose values are all Strings' unless valid
    end

    def validate_android
      return unless @fields.key?('android') && @fields.key?('android_v2')
      raise InvalidMessageError, 'android and android_v2 cannot be combined'
    end

    def normalize_topic(value)
      topic = value.sub(TOPIC_PREFIX, '')
      raise InvalidMessageError, 'topic contains invalid characters' unless topic =~ TOPIC_FORMAT
      topic
    end
  end
end

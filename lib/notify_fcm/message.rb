# frozen_string_literal: true

module NotifyFcm
  # A validated copy of an FCM v1 +message+ Hash. The caller's Hash is never mutated.
  class Message
    TARGETS = %w[token fid topic condition].freeze
    TOPIC_FORMAT = /\A[a-zA-Z0-9\-_.~%]+\z/
    TOPIC_PREFIX = %r{\A/topics/}
    RESERVED_DATA_KEYS = %w[from message_type].freeze
    RESERVED_DATA_PREFIXES = %w[google. gcm.notification.].freeze
    PLATFORMS = %w[android android_v2 androidV2 webpush].freeze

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

    # json's default max_nesting: a deeper copy is refused, which also stops a cyclic structure.
    MAX_DEPTH = 100

    # A deep copy of +value+ whose every String (and Hash key) is UTF-8, so the result does not depend on whether the
    # installed json validates text. It stops at the first problem: the block is called once, with :text for a String
    # that is not valid text, or with :depth when the nesting exceeds MAX_DEPTH or a container contains itself (found
    # as soon as a container on the current path comes up again), and nil is returned. Nothing deeper is copied, so a
    # cyclic or very deep structure cannot overflow the stack. A structure that shares
    # a sub-structure without a cycle is accepted. The caller reports the problem outside any rescue block (no cause).
    def self.deep_utf8(value, &problem)
      path = {}.compare_by_identity
      kind = catch(:notify_fcm_problem) { return copy_value(value, 0, path) }
      problem.call(kind)
      nil
    end

    def self.copy_value(value, depth, path)
      case value
      when Hash, Array
        throw :notify_fcm_problem, :depth if depth >= MAX_DEPTH || path.key?(value)
        path[value] = true
        copy = copy_container(value, depth + 1, path)
        path.delete(value)
        copy
      when String
        normalize_text(value) || throw(:notify_fcm_problem, :text)
      else value
      end
    end

    def self.copy_container(value, depth, path)
      return value.map { |item| copy_value(item, depth, path) } if value.is_a?(Array)
      copy = {}
      value.each { |name, item| copy[copy_value(name.to_s, depth, path)] = copy_value(item, depth, path) }
      copy
    end

    # True for the top-level data keys FCM reserves (NF-43).
    def self.reserved_data_key?(name)
      RESERVED_DATA_KEYS.include?(name) || name.start_with?(*RESERVED_DATA_PREFIXES)
    end

    def initialize(input)
      raise InvalidMessageError, 'message must be a Hash' unless input.is_a?(Hash)
      @problem = nil
      @fields = Message.deep_utf8(input) { |kind| @problem ||= kind }
      raise InvalidMessageError, 'message text must be valid UTF-8' if @problem == :text
      raise InvalidMessageError, "message is nested more than #{MAX_DEPTH} levels deep (or refers to itself)" unless @problem.nil?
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

    # The request body JSON; +token+ is added as the target for batches, in the message field +field+.
    def envelope(validate_only, token = nil, field = 'token')
      fields = token.nil? ? @fields : @fields.merge(field => token)
      body = { 'message' => fields }
      body['validate_only'] = true if validate_only
      json = begin
        JSON.generate(body, max_nesting: MAX_DEPTH + 1)
      rescue JSON::JSONError, EncodingError
        nil
      end
      raise InvalidMessageError, 'message cannot be serialised to JSON' if json.nil?
      json
    end

    private

    # data, android.data and webpush.data are string maps in the v1 schema; the top-level keys FCM reserves are refused.
    def validate_data
      check_string_map('data', @fields['data'])
      check_reserved_keys(@fields['data'])
      PLATFORMS.each do |platform|
        config = @fields[platform]
        check_string_map("#{platform}.data", config['data']) if config.is_a?(Hash)
      end
    end

    def check_string_map(name, map)
      return if map.nil?
      raise InvalidMessageError, "#{name} must be a Hash whose values are all Strings" unless map.is_a?(Hash)
      key = map.keys.find { |name_in_map| !map[name_in_map].is_a?(String) }
      raise InvalidMessageError, "#{name} value of key #{key.inspect} must be a String" unless key.nil?
    end

    def check_reserved_keys(data)
      return if data.nil?
      reserved = data.keys.find { |name| Message.reserved_data_key?(name) }
      raise ReservedDataKeyError, "data key #{reserved.inspect} is reserved by FCM" unless reserved.nil?
    end

    def validate_android
      return unless @fields.key?('android') && (@fields.key?('android_v2') || @fields.key?('androidV2'))
      raise InvalidMessageError, 'android cannot be combined with android_v2 or androidV2'
    end

    def normalize_topic(value)
      topic = value.sub(TOPIC_PREFIX, '')
      raise InvalidMessageError, 'topic contains invalid characters' unless topic =~ TOPIC_FORMAT
      topic
    end
  end
end

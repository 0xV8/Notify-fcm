# frozen_string_literal: true

# Deprecated facade with the notify_fcm 1.x interface, running on top of the FCM HTTP v1 API.
# New code should use NotifyFcm::Client.
class NOTIFY_FCM
  PASS_THROUGH_OPTIONS = [:project_id, :concurrency, :endpoint, :token_uri, :ca_file].freeze
  PRIORITY_LEVELS = { 'high' => :high, '10' => :high, 'normal' => :normal, '5' => :normal }.freeze
  ANDROID_PRIORITY = { high: 'HIGH', normal: 'NORMAL' }.freeze
  APNS_PRIORITY = { high: '10', normal: '5' }.freeze
  ERROR_NAMES = {
    'UNREGISTERED' => 'NotRegistered',
    'SENDER_ID_MISMATCH' => 'MismatchSenderId',
    'UNAVAILABLE' => 'Unavailable',
    'INTERNAL' => 'InternalServerError',
    'THIRD_PARTY_AUTH_ERROR' => 'InvalidApnsCredential'
  }.freeze
  MISMATCH_TEXT = 'MismatchSenderId: the service account does not belong to the Firebase project of these tokens'
  DEPRECATION_TEXT = '[notify_fcm] DEPRECATION: NOTIFY_FCM is deprecated; use NotifyFcm::Client (see README). ' \
                     'It will be removed in 3.0.'
  SEND_DEPRECATION_TEXT = '[notify_fcm] DEPRECATION: NOTIFY_FCM#send(tokens) is deprecated; use #deliver(tokens). ' \
                          'It will be removed in 3.0.'

  attr_accessor :body, :title, :icon, :sound, :vibrate, :color, :priority, :image, :data, :click_action

  # +credentials+ is a service-account file path, JSON text, Hash or IO. A legacy server key raises
  # NotifyFcm::LegacyApiKeyError.
  def initialize(credentials, options = {})
    NotifyFcm::Deprecation.warn_once(:legacy, DEPRECATION_TEXT)
    settings = {}
    options.each { |name, value| settings[name.to_sym] = value }
    ignored = settings.keys - PASS_THROUGH_OPTIONS - [:timeout]
    unless ignored.empty?
      NotifyFcm::Deprecation.warn("[notify_fcm] WARNING: NOTIFY_FCM ignores unsupported options: #{ignored.join(', ')}")
    end
    @client = NotifyFcm::Client.new(**client_options(credentials, settings))
  end

  # Sends the notification to every token; returns the 1.x result Hash.
  def send_notification(registration_ids, _options = {})
    raise ArgumentError, 'Body is missing' if body.nil?
    tokens = Array(registration_ids)
    raise ArgumentError, 'DeviceToken not Found' if tokens.empty?
    batch = @client.deliver_all(tokens, build_message)
    error = batch.error
    # A stopped batch that already delivered something reports per-token outcomes, so a 1.x retry cannot duplicate.
    return completed(batch) if error.nil? || (error.is_a?(NotifyFcm::Error) && batch.success_count > 0)
    failed(error)
  end

  alias_method :deliver, :send_notification

  # 1.x aliased +send+ to +send_notification+; that is kept for token lists only, so Object#send works again.
  def send(*args, &block)
    return super unless args.first.is_a?(Array)
    NotifyFcm::Deprecation.warn_once(:send, SEND_DEPRECATION_TEXT)
    send_notification(*args)
  end
  respond_to?(:ruby2_keywords, true) && ruby2_keywords(:send)

  def inspect
    "#<NOTIFY_FCM project_id=#{@client.project_id} client_email=#{@client.client_email}>"
  end

  private

  def client_options(credentials, settings)
    options = { credentials: credentials }
    PASS_THROUGH_OPTIONS.each { |name| options[name] = settings[name] if settings.key?(name) }
    if settings.key?(:timeout)
      options[:open_timeout] = settings[:timeout]
      options[:read_timeout] = settings[:timeout]
    end
    options
  end

  def build_message
    level = priority_level
    notification = present('title' => title, 'body' => body, 'image' => image)
    android_notification = present('icon' => icon, 'color' => color, 'sound' => sound, 'click_action' => click_action,
                                   'default_vibrate_timings' => vibrate != false)
    android = present('priority' => ANDROID_PRIORITY[level], 'notification' => android_notification)
    aps = present('sound' => sound, 'category' => click_action)
    apns = present('headers' => present('apns-priority' => APNS_PRIORITY[level]),
                   'payload' => present('aps' => aps))
    present('notification' => notification, 'android' => android, 'apns' => apns, 'data' => data_fields)
  end

  # Drops nil values and empty Hashes.
  def present(fields)
    fields.reject { |_name, value| value.nil? || (value.is_a?(Hash) && value.empty?) }
  end

  def priority_level
    return nil if priority.nil?
    level = PRIORITY_LEVELS[priority.to_s.downcase]
    raise ArgumentError, "priority must be 'high' or 'normal'" if level.nil?
    level
  end

  def data_fields
    return nil if data.nil?
    raise ArgumentError, 'data must be a Hash' unless data.is_a?(Hash)
    fields = {}
    data.each { |name, value| fields[name.to_s] = data_value(value) unless value.nil? }
    fields
  end

  def data_value(value)
    case value
    when String then value
    when Hash, Array then json_text(value)
    else value.to_s
    end
  end

  def json_text(value)
    json = begin
      JSON.generate(value)
    rescue JSON::JSONError, EncodingError
      nil
    end
    raise NotifyFcm::InvalidMessageError, 'data cannot be serialised to JSON' if json.nil?
    json
  end

  def completed(batch)
    results = batch.results
    if wrong_project?(results)
      NotifyFcm::Deprecation.warn("[notify_fcm] WARNING: #{MISMATCH_TEXT}")
      return { status: 'failed', response: MISMATCH_TEXT }
    end
    { status: 'success',
      response: { 'multicast_id' => nil, 'success' => batch.success_count,
                  'failure' => results.size - batch.success_count, 'canonical_ids' => 0,
                  'results' => results.map { |result| legacy_result(result) } } }
  end

  # Nothing delivered and every failure is SENDER_ID_MISMATCH (or a stale token): the credentials belong to another
  # project, and callers must not prune their tokens because of it.
  def wrong_project?(results)
    return false if results.any? { |result| result.nil? || result.success? }
    mismatch = lambda { |result| result.error_code == 'SENDER_ID_MISMATCH' }
    results.any?(&mismatch) && results.all? { |result| mismatch.call(result) || result.invalid_token? }
  end

  def legacy_result(result)
    return { 'error' => 'Unavailable' } if result.nil?
    result.success? ? { 'message_id' => result.message_id } : { 'error' => error_name(result) }
  end

  # Only a token FCM reports as unusable becomes InvalidRegistration; payload errors keep their own name.
  def error_name(result)
    code = result.error_code
    return 'InvalidRegistration' if code == 'INVALID_ARGUMENT' && result.invalid_token?
    ERROR_NAMES.fetch(code, code)
  end

  def failed(error)
    return { status: 'failed', response: 'Authentication Error!' } if error.is_a?(NotifyFcm::AuthenticationError)
    return { status: 'failed', response: request_failure_text(error.result) } if error.is_a?(NotifyFcm::RequestError)
    # 1.x let network exceptions through.
    raise(error.is_a?(NotifyFcm::TransportError) && error.original || error)
  end

  def request_failure_text(result)
    return 'Json Fields are invalid' if result.error_code == 'INVALID_ARGUMENT'
    return 'Server is temporarily unavailable.' if [503, 429].include?(result.status)
    'FCM internal server error!'
  end
end

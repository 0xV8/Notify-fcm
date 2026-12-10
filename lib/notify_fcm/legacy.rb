# frozen_string_literal: true

# Deprecated facade with the notify_fcm 1.x interface, running on top of the FCM HTTP v1 API (NotifyFcm::Client).
# New code should use NotifyFcm::Client. The 1.x pipeline is kept (build_body, message_body, response_builder and
# parse_response, overridable in subclasses); only the HTTP transport is replaced.
class NOTIFY_FCM
  # What stands in for the HTTParty response: the status code and body the 1.x parse_response reads, plus the
  # accessors of HTTParty's response that subclasses may use.
  class Response
    attr_reader :code, :body

    def initialize(code, body)
      @code = code
      @body = body
    end

    def headers
      {}
    end

    def success?
      code == 200
    end

    def parsed_response
      JSON.parse(body) unless body.empty?
    end

    def to_s
      body
    end

    # HTTParty::Response answers [] and every other method of the parsed body (dig, to_h, each, keys ...).
    def [](key)
      parsed_response[key]
    end

    def respond_to_missing?(name, include_private = false)
      parsed = parsed_response
      parsed.respond_to?(name, include_private) || super
    end

    private

    def method_missing(name, *arguments, &block)
      parsed = parsed_response
      return super unless parsed.respond_to?(name)
      parsed.public_send(name, *arguments, &block)
    end
  end

  # Options of 1.x (HTTParty) that are honoured, and the names they go by in NotifyFcm::Client.
  PASS_THROUGH_OPTIONS = {
    project_id: :project_id, concurrency: :concurrency, max_retries: :max_retries, endpoint: :endpoint,
    token_uri: :token_uri, ssl_ca_file: :ca_file, ca_file: :ca_file, ssl_ca_path: :ca_path, ca_path: :ca_path,
    proxy: :proxy
  }.freeze
  TIMEOUTS = [:open_timeout, :read_timeout, :write_timeout].freeze
  PROXY_PARTS = [:http_proxyaddr, :http_proxyport, :http_proxyuser, :http_proxypass].freeze
  DRY_RUN_OPTIONS = [:validate_only, :dry_run].freeze
  HONOURED_OPTIONS = (PASS_THROUGH_OPTIONS.keys + TIMEOUTS + PROXY_PARTS + DRY_RUN_OPTIONS + [:timeout]).freeze
  # 1.x did not retry and waited up to a minute.
  LEGACY_DEFAULTS = { open_timeout: 60, read_timeout: 60, write_timeout: 60, max_retries: 0 }.freeze
  # The configuration methods and accessors that HTTParty's ClassMethods define (the public `def`s of the gem's main file and
  # the readers and writers of mattr_inheritable), taken from a static scan of the 33 releases 0.15.0 to 0.25.1,
  # apart from the ones NOTIFY_FCM honours (default_options, default_options=, default_timeout, open_timeout,
  # read_timeout, write_timeout, http_proxy, ssl_ca_file, ssl_ca_path) and HTTParty's request methods (get, post, patch,
  # put, delete, move, copy, head, options, mkcol, lock, unlock, build_request), which are not provided.
  IGNORED_CLASS_METHODS = %w[
    base_uri basic_auth ciphers connection_adapter cookies debug_output default_cookies default_cookies= default_params
    digest_auth disable_rails_query_string_format follow_redirects format foul headers logger
    maintain_method_across_redirects no_follow parser pem pkcs12 query_string_normalizer raise_on resend_on_redirect
    skip_decompression ssl_version uri_adapter
  ].freeze
  OPTIONS_LOCK = Mutex.new

  PRIORITY_LEVELS = { 'high' => :high, '10' => :high, 'normal' => :normal, '5' => :normal }.freeze
  ANDROID_PRIORITY = { high: 'HIGH', normal: 'NORMAL' }.freeze
  APNS_PRIORITY = { high: '10', normal: '5' }.freeze
  COLOR = /\A#\h{6}\z/
  BODY_FIELDS = %w[registration_ids to condition dry_run notification data priority time_to_live collapse_key
                   content_available mutable_content restricted_package_name].freeze
  NOTIFICATION_KEYS = %w[title body image icon color sound tag click_action android_channel_id badge subtitle
                         body_loc_key body_loc_args title_loc_key title_loc_args vibrate priority].freeze
  HTTPS_LINK = %r{\Ahttps://\S+\z}
  TOPIC_PREFIX = '/topics/'
  ERROR_NAMES = {
    'UNREGISTERED' => 'NotRegistered',
    'SENDER_ID_MISMATCH' => 'MismatchSenderId',
    'UNAVAILABLE' => 'Unavailable',
    'INTERNAL' => 'InternalServerError',
    'UNSPECIFIED_ERROR' => 'InternalServerError',
    'THIRD_PARTY_AUTH_ERROR' => 'InvalidApnsCredential',
    'THIRD_PARTY_PERMISSION_DENIED' => 'InvalidApnsCredential',
    'QUOTA_EXCEEDED' => 'DeviceMessageRateExceeded'
  }.freeze
  DRY_RUN_MESSAGE_ID = 'fake_message_id'
  MISMATCH_TEXT = 'MismatchSenderId: the service account does not belong to the Firebase project of these tokens'
  DEPRECATION_TEXT = '[notify_fcm] DEPRECATION: NOTIFY_FCM is deprecated; use NotifyFcm::Client (see README). ' \
                     'It will be removed in 3.0.'
  SEND_DEPRECATION_TEXT = '[notify_fcm] DEPRECATION: NOTIFY_FCM#send(tokens) is deprecated; use #deliver(tokens). ' \
                          'It will be removed in 3.0.'
  UNUSABLE_TEXT = 'NOTIFY_FCM was not given a service account, and Google removed the legacy FCM API (server keys) ' \
                  'in June 2024: every send returns "Authentication Error!" until GOOGLE_APPLICATION_CREDENTIALS ' \
                  'names a service-account JSON file (see README, "Upgrading from 1.x").'

  # HTTParty-style class configuration (1.x included HTTParty): a Hash merged under the options of +new+, and the
  # methods that write into it. Subclasses start with a copy, as with HTTParty. As HTTParty did when it was included,
  # the class sets its Hash when it is defined, and Ruby copies class instance variables by reference, so a dup or clone
  # of the class shares the original's options, as in 1.x.
  @default_options = {}

  class << self
    # HTTParty's inheritance rule: a subclass starts with a copy of its parent's raw options (see +inherited+), and each
    # read stores and returns the parent's current options merged under a deep copy of its own, so a setting the
    # parent gains later reaches the subclass while a key the subclass already holds keeps its value. The parent is
    # read before the lock is taken (the lock is not reentrant).
    def default_options
      # The root is the class whose superclass has no class-level options (NOTIFY_FCM, or a copy made by dup or clone).
      return OPTIONS_LOCK.synchronize { @default_options } unless superclass.respond_to?(:default_options)
      inherited_options = superclass.default_options
      OPTIONS_LOCK.synchronize do
        @default_options = notify_fcm_deep_dup(inherited_options.merge(@default_options))
      end
    end

    def default_options=(options)
      OPTIONS_LOCK.synchronize { @default_options = options }
    end

    # The honoured setters return the value they set last, as HTTParty's did (`default_options[:key] = value`).
    def default_timeout(seconds)
      notify_fcm_configure(timeout: seconds)
      seconds
    end

    def open_timeout(seconds)
      notify_fcm_configure(open_timeout: seconds)
      seconds
    end

    def read_timeout(seconds)
      notify_fcm_configure(read_timeout: seconds)
      seconds
    end

    def write_timeout(seconds)
      notify_fcm_configure(write_timeout: seconds)
      seconds
    end

    # Without an address there is no proxy: the call with no arguments clears the proxy settings.
    def http_proxy(address = nil, port = nil, user = nil, pass = nil)
      notify_fcm_configure(http_proxyaddr: address, http_proxyport: port, http_proxyuser: user, http_proxypass: pass)
      pass
    end

    def ssl_ca_file(path)
      notify_fcm_configure(ssl_ca_file: path)
      path
    end

    def ssl_ca_path(path)
      notify_fcm_configure(ssl_ca_path: path)
      path
    end

    def inherited(subclass)
      super
      OPTIONS_LOCK.synchronize { subclass.instance_variable_set(:@default_options, @default_options.dup) }
    end

    private

    # Like HTTParty's setters (`default_options[:key] = value`), the write goes through the merged view: a subclass first
    # stores its parent's current options as its own. The read comes first, outside the lock (it is not reentrant).
    def notify_fcm_configure(settings)
      default_options
      OPTIONS_LOCK.synchronize { @default_options.update(settings) }
      nil
    end

    # A copy of the merged options for building a client: the Hash that default_options returns is live (a setter on
    # another thread adds keys to it), so it is copied under the lock and the copy is iterated. default_options is
    # called first, outside the lock (the lock is not reentrant).
    def notify_fcm_options_copy
      current = default_options
      OPTIONS_LOCK.synchronize { current.dup }
    end

    # HTTParty's hash_deep_dup as in 0.24.4 and later: Hashes, Arrays and Procs are copied, everything else is shared
    # (earlier releases shared Arrays, which no option NOTIFY_FCM honours holds).
    def notify_fcm_deep_dup(object)
      case object
      when Hash
        copy = object.dup
        object.each { |name, value| copy[name] = notify_fcm_deep_dup(value) }
        copy
      when Array then object.map { |value| notify_fcm_deep_dup(value) }
      when Proc then object.dup
      else object
      end
    end
  end

  IGNORED_CLASS_METHODS.each do |name|
    define_singleton_method(name) do |*_arguments|
      NotifyFcm::Deprecation.notice("class #{name}", "NOTIFY_FCM.#{name} is accepted and ignored: requests go to the " \
                                                      'FCM HTTP v1 API through NotifyFcm::Client (see README).')
      nil
    end
  end

  attr_accessor :body, :title, :icon, :sound, :vibrate, :color, :priority

  # The accessors 2.0 adds keep their values in prefixed variables, and message_body reads those variables, never these
  # methods, so a 1.x subclass's own image, data or click_action is sent only by its own message_body or build_body.
  # The readers use notify_fcm_variable: reading an unset variable directly warns under -w on Ruby 2.x.
  def image
    notify_fcm_variable(:@notify_fcm_image)
  end

  def image=(value)
    @notify_fcm_image = value
  end

  def data
    notify_fcm_variable(:@notify_fcm_data)
  end

  def data=(value)
    @notify_fcm_data = value
  end

  def click_action
    notify_fcm_variable(:@notify_fcm_click_action)
  end

  def click_action=(value)
    @notify_fcm_click_action = value
  end

  # +api_key+ is a service account (file path, JSON text, Hash or IO). Anything else, a legacy server key included,
  # is replaced by the service account that GOOGLE_APPLICATION_CREDENTIALS names; without one the instance is created
  # and every send fails with 'Authentication Error!' (1.x never raised here either). Each such send looks once more
  # for that file, so the instance starts sending as soon as it names a usable one.
  def initialize(api_key, options = {})
    @api_key = api_key
    @options = options
    notify_fcm_build_client
  end

  # YAML and Marshal (NF-91): a dump holds the object's own instance variables, as 1.x's did, and never the client, its
  # connections, tokens or closures. Loading restores the variables and nothing else (it never raises): the client is
  # built from @api_key and @options when the object is first used.
  def encode_with(coder)
    notify_fcm_own_variables.each { |name, value| coder[name.to_s.sub('@', '')] = value }
  end

  def init_with(coder)
    coder.map.each { |name, value| instance_variable_set("@#{name}", value) }
  end

  def marshal_dump
    notify_fcm_own_variables
  end

  def marshal_load(variables)
    variables.each { |name, value| instance_variable_set(name, value) }
  end

  # Sends the notification to every token; returns the 1.x result Hash. The checks and the pipeline are 1.x's.
  def send_notification(registration_ids, options = {})
    built = notify_fcm_client
    raise ArgumentError, 'Api Key not Found' if built.nil? && notify_fcm_variable(:@api_key).nil?
    raise ArgumentError, 'Body is missing' if body.nil?
    raise ArgumentError, 'DeviceToken not Found' unless registration_ids.respond_to?(:empty?) && !registration_ids.empty?

    message = message_body
    request = build_body(registration_ids, message)
    response_builder(notify_fcm_transport(built, request, registration_ids))
  end

  alias_method :deliver, :send_notification

  # 1.x aliased +send+ to +send_notification+. That is kept for a token list or a token (a String that is not a
  # method name); anything else is Object#send again.
  def send(*args, &block)
    return super unless notify_fcm_legacy_send?(args.first)
    NotifyFcm::Deprecation.deprecate(:send, SEND_DEPRECATION_TEXT)
    send_notification(*args)
  end
  respond_to?(:ruby2_keywords, true) && ruby2_keywords(:send)

  def build_body(registration_ids, options = {})
    { registration_ids: registration_ids }.merge(options)
  end

  def message_body
    notification = { body: body, title: title, icon: icon, sound: sound, vibrate: vibrate != false, color: color,
                     priority: priority }
    image = notify_fcm_variable(:@notify_fcm_image)
    click_action = notify_fcm_variable(:@notify_fcm_click_action)
    data = notify_fcm_variable(:@notify_fcm_data)
    notification[:image] = image unless image.nil?
    notification[:click_action] = click_action unless click_action.nil?
    message = { notification: notification }
    message[:data] = data unless data.nil?
    message
  end

  def response_builder(response)
    parse_response(response)
  end

  def parse_response(response_body)
    response_data = {}
    res_body = response_body.body || {}
    case response_body.code
    when 200
      body = JSON.parse(res_body) unless res_body.empty?
      response_data[:status] = 'success'
      response_data[:response] = body || {}
    when 400
      response_data[:status] = 'failed'
      response_data[:response] = 'Json Fields are invalid'
    when 401
      response_data[:status] = 'failed'
      response_data[:response] = 'Authentication Error!'
    when 403
      # Never sent by 1.x's endpoint; the transport uses it for credentials of another Firebase project.
      response_data[:status] = 'failed'
      response_data[:response] = MISMATCH_TEXT
    when 503
      response_data[:status] = 'failed'
      response_data[:response] = 'Server is temporarily unavailable.'
    when 500..599
      response_data[:status] = 'failed'
      response_data[:response] = 'FCM internal server error!'
    end
    response_data
  end

  def inspect
    # Never builds the client. Every attempt to build one assigns @notify_fcm_client (nil when it fails).
    return '#<NOTIFY_FCM client not built yet>' unless instance_variable_defined?(:@notify_fcm_client)
    built = notify_fcm_variable(:@notify_fcm_client)
    return '#<NOTIFY_FCM without credentials>' if built.nil?
    "#<NOTIFY_FCM project_id=#{built.project_id} client_email=#{built.client_email}>"
  end

  private

  # Variables that belong to the connection to FCM, not to the object a caller made: never dumped.
  INTERNAL_VARIABLES = [:@notify_fcm_client, :@notify_fcm_dry_client, :@notify_fcm_dry_run, :@notify_fcm_client_builder].freeze
  DUMP_TEXT = 'NOTIFY_FCM built from a stream without a path (StringIO, pipe) cannot be dumped: use a file path, a ' \
              'Hash or GOOGLE_APPLICATION_CREDENTIALS'

  # An instance variable, or nil when it was never set (no warning on Ruby before 3.0).
  def notify_fcm_variable(name)
    instance_variable_defined?(name) ? instance_variable_get(name) : nil
  end

  # The variables a dump holds. A File, or an object that is not an IO but has a to_path (Pathname, Tempfile), is
  # dumped as its path, even if the file is gone (the credentials are read again from the file when the loaded
  # object is first used); any other IO-like input (StringIO, pipe, $stdin) cannot be dumped.
  def notify_fcm_own_variables
    api_key = notify_fcm_variable(:@api_key)
    path = api_key.to_path if api_key.respond_to?(:to_path)
    path = nil if api_key.is_a?(IO) && !api_key.is_a?(File) # a pipe or $stdin (whose to_path is "<STDIN>") is a stream
    raise TypeError, DUMP_TEXT if path.nil? && api_key.respond_to?(:read)
    variables = {}
    (instance_variables.map { |name| name.to_sym } - INTERNAL_VARIABLES).each do |name|
      variables[name] = instance_variable_get(name)
    end
    variables[:@api_key] = path unless path.nil?
    variables
  end

  # The constructor's own logic: notices, options and the client for the credentials. An object that was loaded from
  # a dump has its variables only (a missing @options counts as {}), so its client is built on first use.
  def notify_fcm_build_client
    NotifyFcm::Deprecation.deprecate(:legacy, DEPRECATION_TEXT)
    settings = notify_fcm_symbolize(self.class.__send__(:notify_fcm_options_copy)).merge(notify_fcm_symbolize(notify_fcm_variable(:@options) || {}))
    ignored = settings.keys - HONOURED_OPTIONS
    unless ignored.empty?
      NotifyFcm::Deprecation.notice([:options, ignored], "NOTIFY_FCM ignores these options: #{ignored.join(', ')}")
    end
    @notify_fcm_client = nil # an attempt: set before connecting, so a failed build is told from none
    @notify_fcm_dry_run = DRY_RUN_OPTIONS.any? { |name| notify_fcm_truthy?(settings[name]) }
    @notify_fcm_dry_client = nil
    @notify_fcm_client = notify_fcm_connect(notify_fcm_variable(:@api_key), notify_fcm_client_options(settings))
  end

  # The client, built on first use. When there is none (the credentials file is gone, say, or it is unusable) the
  # answer is nil, with one notice, and the next use tries again.
  def notify_fcm_client
    built = notify_fcm_variable(:@notify_fcm_client)
    return built unless built.nil?
    notify_fcm_build_client
  rescue NotifyFcm::Error => e
    NotifyFcm::Deprecation.notice(:unbuildable, "NOTIFY_FCM could not create its FCM client: #{e.message}")
    nil
  end

  def notify_fcm_symbolize(hash)
    copy = {}
    hash.each { |name, value| copy[name.to_sym] = value }
    copy
  end

  def notify_fcm_legacy_send?(target)
    # A String that is not valid UTF-8 cannot be a method name: it is a token.
    target.is_a?(Array) || (target.is_a?(String) && (!target.valid_encoding? || !respond_to?(target, true)))
  end

  # --- construction ------------------------------------------------------------------------------------------

  # The credentials are read once; the client (and the dry-run client) are built from that copy, which lives in a
  # closure and in no instance variable, so a file removed or an IO or Hash changed later does not matter and a
  # serializer cannot reach the private key.
  def notify_fcm_connect(credentials, options)
    if NotifyFcm::Credentials.account_input?(credentials)
      return notify_fcm_build_with(options, notify_fcm_own_copy(NotifyFcm::Credentials.read(credentials)))
    end
    account = notify_fcm_environment_account(options)
    if account.nil?
      NotifyFcm::Deprecation.notice(:unusable, UNUSABLE_TEXT)
      return nil
    end
    built = notify_fcm_build_with(options, account)
    NotifyFcm::Deprecation.notice(:environment, "NOTIFY_FCM uses the service account #{built.client_email} from " \
                                                  'GOOGLE_APPLICATION_CREDENTIALS instead of the key it was given.')
    built
  end

  def notify_fcm_own_copy(data)
    copy = {}
    data.each { |name, value| copy[name] = value.is_a?(String) ? value.dup : value }
    copy
  end

  def notify_fcm_build_with(options, data)
    @notify_fcm_client_builder = notify_fcm_client_builder(options, data)
    @notify_fcm_client_builder.call({})
  end

  def notify_fcm_client_builder(options, data)
    lambda { |extra| NotifyFcm::Client.new(**options.merge(credentials: data).merge(extra)) }
  end

  # The service-account data of GOOGLE_APPLICATION_CREDENTIALS, or nil when it is unset, unreadable or unusable (a
  # file without a usable project_id is unusable unless the options give one).
  def notify_fcm_environment_account(options)
    data = NotifyFcm::Credentials.read_environment
    project = options[:project_id] || NotifyFcm::Credentials.new(data).project_id
    project.is_a?(String) && project =~ NotifyFcm::Client::PROJECT_ID ? data : nil
  rescue NotifyFcm::ConfigurationError
    nil
  end

  def notify_fcm_client_options(settings)
    options = LEGACY_DEFAULTS.dup
    proxy = notify_fcm_proxy_url(settings)
    options[:proxy] = proxy unless proxy.nil?
    TIMEOUTS.each { |name| notify_fcm_copy_timeout(settings, :timeout, options, name) }
    PASS_THROUGH_OPTIONS.each { |from, to| notify_fcm_copy_option(settings, from, options, to) }
    TIMEOUTS.each { |name| notify_fcm_copy_timeout(settings, name, options, name) }
    options
  end

  def notify_fcm_copy_option(settings, from, options, to)
    options[to] = settings[from] unless settings[from].nil?
  end

  # HTTParty applied a timeout only when it was an Integer or a Float, and 1.x still sent with a zero open_timeout on
  # Ruby 2.0-2.2 and with any write_timeout; anything but an Integer or a Float above 0 (a String from ENV, a Rational,
  # 0, -1) is ignored with a notice, and :timeout or the default applies. nil means the default, without a notice (NF-80).
  def notify_fcm_copy_timeout(settings, from, options, to)
    value = settings[from]
    return if value.nil?
    if (value.is_a?(Integer) || value.is_a?(Float)) && value > 0
      options[to] = value
    else
      NotifyFcm::Deprecation.notice(:timeout, 'NOTIFY_FCM ignores a timeout option that is not an Integer or a Float greater than zero')
    end
  end

  # 1.x passed http_proxyaddr, http_proxyport, http_proxyuser and http_proxypass to Net::HTTP; Client takes a URL.
  def notify_fcm_proxy_url(settings)
    address = settings[:http_proxyaddr]
    return nil if address.nil?
    user = settings[:http_proxyuser]
    credentials = user.nil? ? '' : "#{notify_fcm_escape(user)}:#{notify_fcm_escape(settings[:http_proxypass])}@"
    "http://#{credentials}#{address}:#{settings[:http_proxyport] || 80}"
  end

  def notify_fcm_escape(text)
    URI.encode_www_form_component(text.to_s).gsub('+', '%20')
  end

  # --- transport (replaces HTTParty's post) -----------------------------------------------------------------------

  def notify_fcm_transport(built, request, requested)
    return notify_fcm_response(401, '') if built.nil?
    fields = notify_fcm_string_keys(request)
    dry = @notify_fcm_dry_run || notify_fcm_truthy?(fields['dry_run'])
    notify_fcm_send_fields(dry ? notify_fcm_dry_client : built, fields, requested, dry)
  rescue NotifyFcm::ReservedDataKeyError
    notify_fcm_rejected(fields, requested, dry)
  rescue NotifyFcm::InvalidMessageError
    notify_fcm_response(400, '')
  rescue NotifyFcm::AuthenticationError, NotifyFcm::TransportError => e
    notify_fcm_failed(e)
  ensure
    # 1.x opened a connection per request: the facade keeps none open between sends.
    built.close unless built.nil?
    dry_built = notify_fcm_variable(:@notify_fcm_dry_client)
    dry_built.close unless dry_built.nil?
  end

  # The same settings with validate_only: true, created once when the first dry run needs it (tokens are shared
  # through the process-wide token cache).
  def notify_fcm_dry_client
    @notify_fcm_dry_client ||= @notify_fcm_client_builder.call(validate_only: true)
  end

  def notify_fcm_send_fields(sender, fields, requested, dry)
    message = notify_fcm_v1_message(fields)
    target = notify_fcm_single_target(fields)
    return notify_fcm_topic_response(sender.deliver(message.merge(target[0] => target[1])), dry) unless target.nil?
    tokens = notify_fcm_tokens_of(fields, requested)
    sendable = tokens.each_index.select { |index| notify_fcm_usable_token?(tokens[index]) }
    batch = if sendable.empty?
              NotifyFcm::BatchResult.new([], [], nil)
            else
              sender.deliver_all(sendable.map { |index| tokens[index] }, message)
            end
    notify_fcm_outcome(batch, tokens.size, sendable, dry)
  end

  # A condition, or a +to+ naming a topic, is one message to that target (how 1.x subclasses sent to them).
  def notify_fcm_single_target(fields)
    to = fields['to']
    return ['condition', fields['condition']] if fields.key?('condition')
    return ['topic', to] if to.is_a?(String) && to.start_with?(TOPIC_PREFIX)
    nil
  end

  def notify_fcm_truthy?(value)
    ![nil, false, 0, '0', 'false', ''].include?(value)
  end

  # The legacy answer for a topic or condition send.
  def notify_fcm_topic_response(result, dry)
    return notify_fcm_response(200, JSON.generate('message_id' => dry ? DRY_RUN_MESSAGE_ID : notify_fcm_numeric_id(result.message_id))) if result.success?
    code = notify_fcm_topic_failure_code(result.status)
    return notify_fcm_response(code, '') unless code.nil?
    name = result.status == 429 ? 'TopicsMessageRateExceeded' : notify_fcm_error_name(result)
    notify_fcm_response(200, JSON.generate('error' => name))
  end

  # Request-level failures are 1.x's failed hashes (so callers that retry on them still do); a 429 and the
  # per-target errors (an unknown topic, a mismatch) keep the success shape.
  def notify_fcm_topic_failure_code(status)
    case status
    when 400, 401, 503 then status
    when 500..599 then 500
    end
  end

  def notify_fcm_numeric_id(id)
    id =~ /\A\d+\z/ ? id.to_i : id
  end

  # A message the v1 checks reject for a reserved data key: the legacy API answered each token with InvalidDataKey.
  def notify_fcm_rejected(fields, requested, dry)
    return notify_fcm_response(200, JSON.generate('error' => 'InvalidDataKey')) unless notify_fcm_single_target(fields).nil?
    size = notify_fcm_tokens_of(fields, requested).size
    notify_fcm_document(Array.new(size) { { 'error' => 'InvalidDataKey' } }, 0, dry)
  end

  def notify_fcm_response(code, body)
    Response.new(code, body)
  end

  def notify_fcm_string_keys(hash)
    copy = {}
    hash.each { |name, value| copy[name.to_s] = value } if hash.is_a?(Hash)
    copy
  end

  def notify_fcm_tokens_of(fields, requested)
    # A +to+ that is a token is the one target; the legacy API took either +to+ or registration_ids.
    ids = fields['to'].is_a?(String) ? [fields['to']] : fields['registration_ids']
    ids = fields['to'] if ids.nil?
    ids = requested if ids.nil?
    ids.is_a?(Array) ? ids : [ids]
  end

  def notify_fcm_usable_token?(token)
    token.is_a?(String) && !token.empty? && !NotifyFcm::Message.normalize_text(token).nil?
  end

  # When the batch completed, or stopped after something was delivered, 1.x's per-token results are returned, so a
  # 1.x retry cannot send anything twice; otherwise the request-level outcome decides.
  def notify_fcm_outcome(batch, size, sendable, dry)
    error = batch.error
    return notify_fcm_completed(batch, size, sendable, dry) if error.nil? || (error.is_a?(NotifyFcm::Error) && batch.success_count > 0)
    notify_fcm_failed(error)
  end

  def notify_fcm_completed(batch, size, sendable, dry)
    results = batch.results
    if notify_fcm_wrong_project?(results)
      NotifyFcm::Deprecation.notice(:mismatch, MISMATCH_TEXT)
      return notify_fcm_response(403, '')
    end
    entries = Array.new(size) { { 'error' => 'InvalidRegistration' } }
    sendable.each_with_index { |position, index| entries[position] = notify_fcm_legacy_result(results[index], dry) }
    notify_fcm_document(entries, batch.success_count, dry)
  end

  # The legacy multicast answer. A dry run has the id -1 and a fake message id for every accepted token.
  def notify_fcm_document(entries, success, dry)
    id = dry ? -1 : rand(2**63 - 1) + 1
    body = { 'multicast_id' => id, 'success' => success, 'failure' => entries.size - success, 'canonical_ids' => 0,
             'results' => entries }
    notify_fcm_response(200, JSON.generate(body))
  end

  # Nothing delivered and every failure is SENDER_ID_MISMATCH (or a stale token): the credentials belong to another
  # project, and callers must not prune their tokens because of it.
  def notify_fcm_wrong_project?(results)
    return false if results.any? { |result| result.nil? || result.success? }
    mismatch = lambda { |result| result.error_code == 'SENDER_ID_MISMATCH' }
    results.any?(&mismatch) && results.all? { |result| mismatch.call(result) || result.invalid_token? }
  end

  def notify_fcm_legacy_result(result, dry)
    return { 'error' => 'Unavailable' } if result.nil?
    return { 'error' => notify_fcm_error_name(result) } unless result.success?
    { 'message_id' => dry ? DRY_RUN_MESSAGE_ID : result.message_id }
  end

  # Every value is a 1.x error name. Only a token FCM reports as unusable becomes InvalidRegistration.
  def notify_fcm_error_name(result)
    return 'InvalidRegistration' if result.error_code == 'INVALID_ARGUMENT' && result.invalid_token?
    ERROR_NAMES.fetch(result.error_code) { notify_fcm_other_error_name(result.status) }
  end

  def notify_fcm_other_error_name(status)
    return 'DeviceMessageRateExceeded' if status == 429
    status >= 500 ? 'InternalServerError' : 'InvalidParameters'
  end

  def notify_fcm_failed(error)
    return notify_fcm_response(401, '') if error.is_a?(NotifyFcm::AuthenticationError)
    return notify_fcm_response(notify_fcm_request_code(error.result), '') if error.is_a?(NotifyFcm::RequestError)
    # 1.x let network exceptions through.
    raise(error.is_a?(NotifyFcm::TransportError) && error.original || error)
  end

  def notify_fcm_request_code(result)
    return 400 if result.error_code == 'INVALID_ARGUMENT'
    [503, 429].include?(result.status) ? 503 : 500
  end

  # --- 1.x request body -> FCM v1 message (NF-83) -------------------------------------------------------------------

  def notify_fcm_v1_message(fields)
    notification = notify_fcm_string_keys(fields['notification'])
    ignored = (fields.keys - BODY_FIELDS)
    time_to_live = notify_fcm_ttl_seconds(fields['time_to_live'])
    ignored << 'time_to_live' if !fields['time_to_live'].nil? && time_to_live.nil?
    unless ignored.empty?
      NotifyFcm::Deprecation.notice([:body, ignored], "NOTIFY_FCM ignores these request fields: #{ignored.join(', ')}")
    end
    unknown = notification.keys - NOTIFICATION_KEYS
    unless unknown.empty?
      NotifyFcm::Deprecation.notice([:notification, unknown], "NOTIFY_FCM ignores these notification keys: #{unknown.join(', ')}")
    end
    level = notify_fcm_priority_level(notification['priority'].nil? ? fields['priority'] : notification['priority'])
    notify_fcm_present('notification' => notify_fcm_present('title' => notification['title'], 'body' => notification['body'],
                                      'image' => notification['image']),
            'android' => notify_fcm_android_config(fields, notification, level, time_to_live),
            'apns' => notify_fcm_apns_config(fields, notification, level, time_to_live),
            'webpush' => notify_fcm_webpush_config(notification),
            'data' => notify_fcm_data_fields(fields['data']))
  end

  def notify_fcm_android_config(fields, notification, level, time_to_live)
    details = notify_fcm_present('icon' => notification['icon'], 'color' => notify_fcm_valid_color(notification['color']),
                      'sound' => notification['sound'], 'tag' => notification['tag'],
                      'click_action' => notification['click_action'],
                      'channel_id' => notification['android_channel_id'],
                      'body_loc_key' => notification['body_loc_key'],
                      'body_loc_args' => notify_fcm_loc_args(notification['body_loc_args']),
                      'title_loc_key' => notification['title_loc_key'],
                      'title_loc_args' => notify_fcm_loc_args(notification['title_loc_args']),
                      'default_vibrate_timings' => notification['vibrate'] != false)
    details = {} if notification.empty?
    notify_fcm_present('priority' => ANDROID_PRIORITY[level], 'ttl' => time_to_live && "#{time_to_live}s",
            'collapse_key' => fields['collapse_key'], 'restricted_package_name' => fields['restricted_package_name'],
            'notification' => details)
  end

  def notify_fcm_apns_config(fields, notification, level, time_to_live)
    alert = notify_fcm_present('subtitle' => notification['subtitle'], 'loc-key' => notification['body_loc_key'],
                    'loc-args' => notify_fcm_loc_args(notification['body_loc_args']),
                    'title-loc-key' => notification['title_loc_key'],
                    'title-loc-args' => notify_fcm_loc_args(notification['title_loc_args']))
    aps = notify_fcm_present('sound' => notification['sound'], 'badge' => notify_fcm_badge(notification['badge']),
                  'category' => notification['click_action'], 'alert' => alert,
                  'content-available' => notify_fcm_flag(fields['content_available']),
                  'mutable-content' => notify_fcm_flag(fields['mutable_content']))
    headers = notify_fcm_present('apns-priority' => APNS_PRIORITY[level], 'apns-expiration' => notify_fcm_apns_expiration(time_to_live),
                      'apns-collapse-id' => fields['collapse_key'])
    notify_fcm_present('headers' => headers, 'payload' => notify_fcm_present('aps' => aps))
  end

  # v1 accepts a web push link that is an https URL only.
  def notify_fcm_webpush_config(notification)
    link = notification['click_action']
    notify_fcm_present('notification' => notify_fcm_present('icon' => notification['icon']),
            'fcm_options' => notify_fcm_present('link' => link.is_a?(String) && link =~ HTTPS_LINK ? link : nil))
  end

  # now + ttl seconds, or "0" (expires at once) for a ttl of 0.
  def notify_fcm_apns_expiration(time_to_live)
    return nil if time_to_live.nil?
    time_to_live.zero? ? '0' : (Time.now.to_i + time_to_live).to_s
  end

  # An Integer, or a String of digits (as the legacy API accepted); anything else is omitted with a notice.
  def notify_fcm_badge(value)
    return nil if value.nil?
    return value if value.is_a?(Integer)
    return value.to_i if value.is_a?(String) && value =~ /\A\d+\z/
    NotifyFcm::Deprecation.notice(:badge, 'NOTIFY_FCM ignores a badge that is not an Integer or a String of digits')
    nil
  end

  # An Array of Strings, or a String holding a JSON array of them (as the legacy API accepted).
  def notify_fcm_loc_args(value)
    return nil if value.nil?
    list = value.is_a?(String) ? notify_fcm_parse_list(value) : value
    return list if list.is_a?(Array) && list.all? { |item| item.is_a?(String) }
    NotifyFcm::Deprecation.notice(:loc_args, 'NOTIFY_FCM ignores *_loc_args that are not an Array of Strings')
    nil
  end

  def notify_fcm_parse_list(text)
    JSON.parse(text)
  rescue JSON::ParserError
    nil
  end

  # Drops nil values and empty Hashes.
  def notify_fcm_present(fields)
    fields.reject { |_name, value| value.nil? || (value.is_a?(Hash) && value.empty?) }
  end

  def notify_fcm_flag(value)
    [true, 1, '1', 'true'].include?(value) ? 1 : nil
  end

  def notify_fcm_ttl_seconds(value)
    value.to_s =~ /\A\d+\z/ ? value.to_i : nil
  end

  # 1.x passed any priority on; v1 knows two, so anything else is dropped (both priorities omitted) with a notice.
  def notify_fcm_priority_level(value)
    return nil if value.nil?
    level = PRIORITY_LEVELS[value.to_s.downcase]
    NotifyFcm::Deprecation.notice(:priority, "NOTIFY_FCM ignores a priority that is not 'high' or 'normal'") if level.nil?
    level
  end

  # v1 accepts #rrggbb only; 1.x passed anything on.
  def notify_fcm_valid_color(value)
    return nil if value.nil?
    return value if value.is_a?(String) && value =~ COLOR
    NotifyFcm::Deprecation.notice(:color, 'NOTIFY_FCM ignores a color that is not in the form #rrggbb')
    nil
  end

  def notify_fcm_data_fields(data)
    return nil if data.nil?
    raise ArgumentError, 'data must be a Hash' unless data.is_a?(Hash)
    fields = {}
    data.each { |name, value| fields[name.to_s] = notify_fcm_data_value(value) unless value.nil? }
    fields
  end

  def notify_fcm_data_value(value)
    case value
    when String then value
    when Hash, Array then notify_fcm_json_text(value)
    else value.to_s
    end
  end

  def notify_fcm_generate_json(value)
    JSON.generate(value)
  rescue JSON::JSONError, EncodingError
    nil
  end

  def notify_fcm_json_text(value)
    invalid = false
    copy = NotifyFcm::Message.deep_utf8(value) { invalid = true }
    json = invalid ? nil : notify_fcm_generate_json(copy)
    raise NotifyFcm::InvalidMessageError, 'data cannot be serialised to JSON' if json.nil?
    json
  end
end

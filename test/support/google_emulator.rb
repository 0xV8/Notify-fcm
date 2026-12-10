# frozen_string_literal: true

require_relative 'tls'
require_relative 'service_account'
require_relative 'test_server'

# Stands in for Google at the network boundary: the OAuth token endpoint (it verifies the RS256 JWT with the
# account's real public key and checks every claim) and FCM's /v1/projects/:id/messages:send (it checks the Bearer
# token). The reply to a message is chosen by the token's prefix ("unregistered-1", "quota-2", ...) or, per token,
# from a script set with #script. Unknown prefixes succeed.
class GoogleEmulator
  FCM_ERROR = 'type.googleapis.com/google.firebase.fcm.v1.FcmError'
  SCENARIOS = [:ok, :unregistered, :invalid_token, :payload_error, :sender_mismatch, :third_party, :unauthenticated,
               :permission_denied, :quota, :unavailable, :internal, :html, :redirect, :oversize, :hangup, :slow,
               :garbage, :truncated, :gzip_garbage, :non_json, :quoting_payload, :echo_payload, :echo_forbidden, :echo_escaped,
               :stalled_body, :bad_length, :garbled_notfound, :garbled_denied, :garbled_payload, :slow_unauthenticated, :close_header,
               :third_party_denied, :unspecified, :hold, :numeric_id, :throttled, :gated_unauthenticated, :gated_unavailable, :gated_ok].freeze
  JSON_HEADERS = { 'Content-Type' => 'application/json; charset=UTF-8' }.freeze

  attr_reader :account, :project_id, :server
  # +echo_assertion+ makes the token endpoint reject every exchange with an error that quotes the assertion.
  attr_accessor :retry_after, :slow_seconds, :expires_in, :echo_assertion

  # Options: :project_id, :expires_in, :retry_after (header value, default "0"; nil omits it), :slow_seconds.
  def initialize(account, options = {})
    @account = account
    @project_id = options.fetch(:project_id, 'test-project')
    @expires_in = options.fetch(:expires_in, 3600)
    @retry_after = options.fetch(:retry_after, '0')
    @slow_seconds = options.fetch(:slow_seconds, 1.0)
    @echo_assertion = false
    @hold_count = 1
    @held = 0
    @hold_signal = ConditionVariable.new
    @gate_open = false
    @lock = Mutex.new
    @valid_tokens = {}
    @issued = []
    @scripts = {}
    @token_replies = []
    @token_requests = []
    @sends = []
    @server = TestServer.new(TestTls.server_context) { |request| route(request) }
    # With :token_server the token endpoint listens on a port of its own, so a proxy can tell it from FCM.
    @token_server = options[:token_server] ? TestServer.new(TestTls.server_context) { |request| route(request) } : nil
  end

  def url
    @server.url
  end

  # Requests for a token named hold-* are answered only once +count+ of them are in flight at the same moment, so a
  # test can make requests overlap without sleeping.
  def hold_until(count)
    @lock.synchronize do
      @hold_count = count
      @held = 0
    end
  end

  # Requests for a token named gated_unauthenticated-* (401) or gated_unavailable-* (503) wait until the test opens the gate.
  def open_gate
    @lock.synchronize do
      @gate_open = true
      @hold_signal.broadcast
    end
  end

  def token_uri
    "#{(@token_server || @server).url}/token"
  end

  def stop
    @server.stop
    @token_server.stop if @token_server
  end

  def errors
    @server.errors + (@token_server ? @token_server.errors : [])
  end

  # Replies (scenario names) used, in order, for the next requests addressed to +token+.
  def script(token, replies)
    @lock.synchronize { (@scripts[token] ||= []).concat(replies) }
  end

  # Raw [status, headers, body] replies for the next token requests (before any real exchange).
  def script_token_replies(replies)
    @lock.synchronize { @token_replies.concat(replies) }
  end

  # Makes every access token issued so far invalid, as Google does after expiry or revocation.
  def revoke_tokens
    @lock.synchronize { @valid_tokens.clear }
  end

  # Makes a token that a token_provider returns valid for the send route.
  def accept_token(value)
    @lock.synchronize { @valid_tokens[value] = true }
  end

  # Access tokens issued so far.
  def issued_tokens
    @lock.synchronize { @issued.dup }
  end

  def token_requests
    @lock.synchronize { @token_requests.dup }
  end

  # Parsed JSON bodies of the message requests that reached the send route with a valid Bearer token.
  def messages
    @lock.synchronize { @sends.dup }
  end

  # All message requests (valid or not) as TestServer::Request objects.
  def send_requests
    @server.requests.select { |request| request.path.end_with?(':send') }
  end

  private

  def route(request)
    if request.verb == 'POST' && request.path == '/token'
      token_reply(request)
    elsif request.verb == 'POST' && request.path == "/v1/projects/#{@project_id}/messages:send"
      send_reply(request)
    else
      error_reply(404, 'NOT_FOUND', 'Requested entity was not found.')
    end
  end

  def token_reply(request)
    @lock.synchronize { @token_requests << request }
    scripted = @lock.synchronize { @token_replies.shift }
    return scripted if scripted
    form = request.form
    problem = grant_problem(form) || assertion_problem(form['assertion'].to_s)
    problem = "Bad assertion #{form['assertion']}" if @echo_assertion
    return json_reply(400, 'error' => 'invalid_grant', 'error_description' => problem) if problem
    token = @lock.synchronize do
      value = "ya29.emulated-#{@issued.size + 1}"
      @issued << value
      @valid_tokens[value] = true
      value
    end
    json_reply(200, 'access_token' => token, 'expires_in' => @expires_in, 'token_type' => 'Bearer')
  end

  def grant_problem(form)
    form['grant_type'] == 'urn:ietf:params:oauth:grant-type:jwt-bearer' ? nil : 'Invalid grant_type'
  end

  def assertion_problem(assertion)
    parts = assertion.split('.')
    return 'Malformed JWT' unless parts.size == 3
    header = JSON.parse(base64url_decode(parts[0]))
    claims = JSON.parse(base64url_decode(parts[1]))
    return 'Unsupported header' unless header['alg'] == 'RS256' && header['typ'] == 'JWT'
    return 'Wrong key id' unless header['kid'] == @account.private_key_id
    verified = @account.key.public_key.verify(OpenSSL::Digest.new('SHA256'), base64url_decode(parts[2]),
                                              "#{parts[0]}.#{parts[1]}")
    return 'Invalid JWT Signature.' unless verified
    claims_problem(claims)
  end

  def claims_problem(claims)
    age = Time.now.to_i - claims['iat'].to_i
    return 'Wrong iss' unless claims['iss'] == @account.client_email
    return 'Wrong scope' unless claims['scope'] == NotifyFcm::SCOPE
    return 'Wrong aud' unless claims['aud'] == token_uri
    return 'Bad iat' unless age >= 25 && age <= 300
    return 'Bad exp' unless claims['exp'] == claims['iat'] + 3600
    nil
  end

  def base64url_decode(text)
    padded = text + '=' * (-text.size % 4)
    padded.tr('-_', '+/').unpack('m').first
  end

  def send_reply(request)
    bearer = request.headers['authorization'].to_s.sub(/\ABearer /, '')
    valid = @lock.synchronize { @valid_tokens[bearer] }
    return error_reply(401, 'UNAUTHENTICATED', 'Request had invalid authentication credentials.') unless valid
    body = request.json
    message = body['message']
    @lock.synchronize { @sends << body }
    target = message['token'] || message['fid'] || message['topic'] || message['condition']
    scenario = @lock.synchronize { (@scripts[target] || []).shift } || topic_as_token?(message) && :invalid_token || scenario_for(target)
    canned(scenario, bearer)
  end

  # Real FCM rejects a registration token that is a topic path (the legacy API accepted it in +to+).
  def topic_as_token?(message)
    message['token'].to_s.start_with?('/topics/')
  end

  def scenario_for(target)
    name = target.to_s[/\A[a-z_]+/].to_s.to_sym
    SCENARIOS.include?(name) ? name : :ok
  end

  def canned(scenario, bearer)
    case scenario
    when :ok then json_reply(200, 'name' => "projects/#{@project_id}/messages/0:#{rand(10**12)}")
    when :unregistered then fcm_error(404, 'NOT_FOUND', 'Requested entity was not found.', 'UNREGISTERED')
    when :invalid_token
      fcm_error(400, 'INVALID_ARGUMENT', 'The registration token is not a valid FCM registration token',
                'INVALID_ARGUMENT')
    when :payload_error
      fcm_error(400, 'INVALID_ARGUMENT', 'Invalid value at message.data', 'INVALID_ARGUMENT')
    when :sender_mismatch then fcm_error(403, 'PERMISSION_DENIED', 'SenderId mismatch', 'SENDER_ID_MISMATCH')
    when :third_party then fcm_error(401, 'UNAUTHENTICATED', 'Auth error from APNS or Web Push Service',
                                     'THIRD_PARTY_AUTH_ERROR')
    when :unauthenticated then error_reply(401, 'UNAUTHENTICATED', 'Request had invalid authentication credentials.')
    when :permission_denied then error_reply(403, 'PERMISSION_DENIED', 'The caller does not have permission')
    when :quota then with_retry_after(fcm_error(429, 'RESOURCE_EXHAUSTED', 'Quota exceeded', 'QUOTA_EXCEEDED'))
    when :unavailable then with_retry_after(fcm_error(503, 'UNAVAILABLE', 'The server is overloaded', 'UNAVAILABLE'))
    when :internal then with_retry_after(fcm_error(500, 'INTERNAL', 'Internal error encountered.', 'INTERNAL'))
    when :quoting_payload then quoting_payload
    when :echo_payload
      fcm_error(400, 'INVALID_ARGUMENT', "Token Bearer #{bearer} denied", 'INVALID_ARGUMENT')
    when :echo_escaped then echo_escaped(bearer)
    when :echo_forbidden then error_reply(403, 'PERMISSION_DENIED', "Token Bearer #{bearer} denied")
    when :stalled_body then TestServer::Truncated.new(200, JSON_HEADERS, 100, '{"name"', @slow_seconds)
    when :bad_length then TestServer::Raw.new("HTTP/1.1 200 OK\r\nContent-Length: abc\r\n\r\n")
    when :html then [502, { 'Content-Type' => 'text/html' }, '<html><body>Bad Gateway</body></html>']
    when :redirect then [302, { 'Location' => 'https://127.0.0.1:1/elsewhere' }, '']
    when :oversize then [200, JSON_HEADERS, '{"name":"' + 'x' * (NotifyFcm::Connection::MAX_BODY_BYTES + 1) + '"}']
    when :hangup then :hangup
    when :third_party_denied
      fcm_error(403, 'PERMISSION_DENIED', 'Permission denied for the third party service', 'THIRD_PARTY_PERMISSION_DENIED')
    when :unspecified then fcm_error(500, 'INTERNAL', 'No more information is available', 'UNSPECIFIED_ERROR')
    when :close_header then [200, JSON_HEADERS.merge('Connection' => 'close'), JSON.generate('name' => "projects/#{@project_id}/messages/0:1")]
    when :garbled_notfound then garbled(404, 'NOT_FOUND', 'UNREGISTERED')
    when :garbled_denied then garbled(403, 'PERMISSION_DENIED', nil)
    when :garbled_payload then garbled(400, 'INVALID_ARGUMENT', 'INVALID_ARGUMENT')
    when :slow_unauthenticated
      sleep(@slow_seconds)
      canned(:unauthenticated, bearer)
    when :hold
      hold
      canned(:ok, bearer)
    when :gated_unauthenticated
      wait_for_gate
      canned(:unauthenticated, bearer)
    when :gated_ok
      wait_for_gate
      canned(:ok, bearer)
    when :gated_unavailable
      wait_for_gate
      canned(:unavailable, bearer)
    when :numeric_id then json_reply(200, 'name' => "projects/#{@project_id}/messages/#{rand(10**12) + 10**12}")
    when :throttled then error_reply(429, 'RESOURCE_EXHAUSTED', 'Too many requests')
    when :slow
      sleep(@slow_seconds)
      canned(:ok, bearer)
    when :garbage then TestServer::Raw.new("NOT HTTP AT ALL\r\n\r\n")
    when :truncated then TestServer::Truncated.new(200, JSON_HEADERS, 100, '{"name"', 0)
    when :gzip_garbage then [200, { 'Content-Encoding' => 'gzip' }, 'this is not gzip data']
    when :non_json then [200, { 'Content-Type' => 'text/plain' }, 'OK']
    end
  end

  def wait_for_gate
    deadline = Time.now + 10
    @lock.synchronize { @hold_signal.wait(@lock, 0.1) until @gate_open || Time.now > deadline }
  end

  def hold
    deadline = Time.now + 10
    @lock.synchronize do
      @held += 1
      @hold_signal.broadcast
      @hold_signal.wait(@lock, 0.1) while @held < @hold_count && Time.now < deadline
    end
  end

  # A payload error whose message quotes the (invalid) message data, which can contain the token text.
  def quoting_payload
    message = "Invalid value at 'message.data[0].value' (TYPE_STRING), \"The registration token is not a valid FCM registration token\""
    details = [{ '@type' => 'type.googleapis.com/google.rpc.BadRequest', 'fieldViolations' => [] },
               { '@type' => FCM_ERROR, 'errorCode' => 'INVALID_ARGUMENT' }]
    json_reply(400, 'error' => { 'code' => 400, 'message' => message, 'status' => 'INVALID_ARGUMENT', 'details' => details })
  end

  # An error that echoes the Bearer token as JSON escapes it (every '/' as '\\/', the first character as \\uXXXX), in the
  # message, in a nested detail and as a Hash key.
  def echo_escaped(bearer)
    escaped = ('\\u%04x' % bearer[0].ord) + bearer[1..-1].gsub('/', '\\/')
    body = "{\"error\":{\"code\":400,\"message\":\"Token #{escaped} denied\",\"status\":\"INVALID_ARGUMENT\"," \
           "\"details\":[{\"@type\":\"#{FCM_ERROR}\",\"errorCode\":\"INVALID_ARGUMENT\"," \
           "\"meta\":{\"#{escaped}\":[\"#{escaped}\"]}}]}}"
    [400, JSON_HEADERS, body]
  end

  # An error document whose message holds a byte that is not valid UTF-8.
  def garbled(status, rpc_status, code)
    details = code ? ",\"details\":[{\"@type\":\"#{FCM_ERROR}\",\"errorCode\":\"#{code}\"}]" : ''
    body = "{\"error\":{\"code\":#{status},\"message\":\"bad \xff byte\",\"status\":\"#{rpc_status}\"#{details}}}"
    [status, JSON_HEADERS, body.b]
  end

  def with_retry_after(reply)
    @retry_after.nil? ? reply : [reply[0], reply[1].merge('Retry-After' => @retry_after), reply[2]]
  end

  def json_reply(status, document)
    [status, JSON_HEADERS, JSON.generate(document)]
  end

  def error_reply(status, rpc_status, message)
    json_reply(status, 'error' => { 'code' => status, 'message' => message, 'status' => rpc_status })
  end

  def fcm_error(status, rpc_status, message, code)
    details = [{ '@type' => FCM_ERROR, 'errorCode' => code }]
    json_reply(status, 'error' => { 'code' => status, 'message' => message, 'status' => rpc_status, 'details' => details })
  end
end

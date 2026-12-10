# frozen_string_literal: true

require 'json'
require 'net/http'
require 'openssl'
require 'thread'
require 'time'
require 'timeout'
require 'uri'
require 'zlib'

# Client for the Firebase Cloud Messaging HTTP v1 API.
module NotifyFcm
  # 1.x loaded cgi, so code that relied on it keeps working: the whole library where Ruby still ships it, only
  # cgi/escape where it does not (requiring cgi there warns). The choice is data: whether cgi/core.rb is on the load path.
  CGI_FEATURES = { true => 'cgi', false => 'cgi/escape' }.freeze
  require CGI_FEATURES.fetch($LOAD_PATH.any? { |directory| File.exist?(File.join(directory, 'cgi', 'core.rb')) })

  FCM_ENDPOINT = 'https://fcm.googleapis.com'
  TOKEN_URI = 'https://oauth2.googleapis.com/token'
  SCOPE = 'https://www.googleapis.com/auth/firebase.messaging'
  # Token endpoints a service-account file may name; any other value is refused so that a
  # supplied credentials file cannot make the gem send signed assertions to an arbitrary host.
  GOOGLE_TOKEN_URIS = [
    'https://oauth2.googleapis.com/token',
    'https://accounts.google.com/o/oauth2/token',
    'https://www.googleapis.com/oauth2/v4/token'
  ].freeze

  # Parses +text+ into a Hash, or returns nil. The parser error is dropped on purpose: its message can
  # quote the source text (for example a private key).
  def self.parse_json_object(text)
    data = begin
      JSON.parse(text.to_s)
    rescue JSON::ParserError, EncodingError
      nil
    end
    data.is_a?(Hash) ? data : nil
  end

  # Server text with invalid UTF-8 gets the bad bytes replaced (the UTF-16 round trip is `String#scrub` for Ruby 2.0),
  # so parsing, matching and filtering it can never raise.
  def self.utf8_text(text)
    return text if text.valid_encoding?
    text.encode(Encoding::UTF_16LE, invalid: :replace).encode(Encoding::UTF_8)
  end

  # Replaces every occurrence of each secret (JWT assertion, access token) in text that came from a server, which
  # may echo the request.
  def self.filter_secrets(text, secrets)
    secrets.inject(text.to_s) { |memo, secret| memo.gsub(secret, '[FILTERED]') }
  end
end

require_relative 'notify_fcm/version'
require_relative 'notify_fcm/errors'
require_relative 'notify_fcm/deprecation'
require_relative 'notify_fcm/credentials'
require_relative 'notify_fcm/jwt'
require_relative 'notify_fcm/token_cache'
require_relative 'notify_fcm/connection'
require_relative 'notify_fcm/connection_pool'
require_relative 'notify_fcm/token_provider'
require_relative 'notify_fcm/message'
require_relative 'notify_fcm/result'
require_relative 'notify_fcm/client'
require_relative 'notify_fcm/legacy'

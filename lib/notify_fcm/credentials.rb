# frozen_string_literal: true

module NotifyFcm
  # A Google service account: client e-mail, RSA key and optional project. Secrets stay inside this object.
  class Credentials
    LEGACY_KEY = /\A(?:AAAA[\w-]{7}:[\w-]{20,}|AIza[\w-]{35})\z/
    LEGACY_KEY_MESSAGE = 'Legacy FCM server keys no longer work: Google removed the legacy FCM API in June 2024. ' \
      'Create a service account key (Firebase console > Project settings > Service accounts > ' \
      'Generate new private key) and pass the JSON file path, JSON text or Hash as credentials. ' \
      'See https://firebase.google.com/docs/cloud-messaging/migrate-v1'

    UNUSABLE_STRING = 'credentials String is not a file path, JSON text or a known key format'

    attr_reader :client_email, :private_key_id, :project_id, :token_uri

    # +source+ is described in the README; +token_uri_override+ is the client's token_uri option.
    def self.load(source, token_uri_override = nil)
      new(read(source), token_uri_override)
    end

    def self.read(source)
      case source
      when nil then read_environment
      when Hash then stringify(source)
      when String then read_string(source)
      else
        raise ConfigurationError, 'credentials must be a path, JSON text, Hash or IO' unless source.respond_to?(:read)
        parse(source.read)
      end
    end

    def self.read_environment
      path = ENV['GOOGLE_APPLICATION_CREDENTIALS']
      if path.nil? || path.empty?
        raise ConfigurationError, 'no credentials given and GOOGLE_APPLICATION_CREDENTIALS is not set'
      end
      raise ConfigurationError, 'GOOGLE_APPLICATION_CREDENTIALS does not name a file' unless File.file?(path)
      parse(File.read(path))
    end

    def self.read_string(text)
      raise ConfigurationError, UNUSABLE_STRING unless text.valid_encoding? && text.encoding.ascii_compatible?
      stripped = text.strip
      return parse(text) if stripped.start_with?('{')
      return parse(File.read(stripped)) if !stripped.include?("\0") && File.file?(stripped)
      raise LegacyApiKeyError, LEGACY_KEY_MESSAGE if stripped =~ LEGACY_KEY
      raise ConfigurationError, UNUSABLE_STRING
    end

    def self.parse(text)
      data = NotifyFcm.parse_json_object(text)
      raise ConfigurationError, 'credentials are not a JSON object' if data.nil?
      data
    end

    def self.stringify(hash)
      result = {}
      hash.each { |name, value| result[name.to_s] = value }
      result
    end

    def initialize(data, token_uri_override = nil)
      raise ConfigurationError, 'credentials type must be "service_account"' unless data['type'] == 'service_account'
      @client_email = required(data, 'client_email')
      @key = load_key(required(data, 'private_key'))
      @private_key_id = text_or_nil(data['private_key_id'])
      @project_id = text_or_nil(data['project_id'])
      @token_uri = token_uri_override || token_uri_from(data['token_uri'])
    end

    # RS256 signature of +data+.
    def sign(data)
      @key.sign(OpenSSL::Digest.new('SHA256'), data)
    end

    def inspect
      "#<#{self.class} client_email=#{@client_email} project_id=#{@project_id}>"
    end

    private

    def required(data, name)
      value = text_or_nil(data[name])
      raise ConfigurationError, "credentials are missing #{name}" if value.nil?
      value
    end

    def text_or_nil(value)
      value if value.is_a?(String) && !value.empty?
    end

    # The error is raised after the rescue block so it carries no cause (the underlying message may quote the key).
    def load_key(pem)
      key = begin
        OpenSSL::PKey::RSA.new(pem, '')
      rescue OpenSSL::PKey::PKeyError, ArgumentError
        nil
      end
      raise ConfigurationError, 'private_key is not a valid RSA private key' unless key && key.private?
      key
    end

    def token_uri_from(value)
      return TOKEN_URI if value.nil?
      return value if GOOGLE_TOKEN_URIS.include?(value)
      raise ConfigurationError, 'credentials token_uri is not a Google token endpoint'
    end
  end
end

# frozen_string_literal: true

module NotifyFcm
  # Sources of OAuth access tokens. Both answer #access_token, #invalidate(token), #client_email and #label.
  module TokenProvider
    # RFC 6750 b64token. Access tokens go into an HTTP header, so anything else (CR/LF in particular, which old
    # Net::HTTP versions pass through) is refused. The text never echoes the token.
    BEARER_TOKEN = %r{\A[A-Za-z0-9\-._~+/]+=*\z}

    def self.validate!(token, source)
      raise AuthenticationError, "#{source} returned an access token in an invalid format" unless token.is_a?(String) && token.b =~ BEARER_TOKEN
      token
    end

    # Exchanges a signed JWT for an access token at Google's token endpoint, with a process-wide cache.
    class ServiceAccount
      GRANT_TYPE = 'urn:ietf:params:oauth:grant-type:jwt-bearer'
      DEFAULT_EXPIRES_IN = 3600
      HEADERS = { 'Content-Type' => 'application/x-www-form-urlencoded', 'Accept' => 'application/json' }.freeze

      def initialize(credentials, connection_options)
        @credentials = credentials
        @token_uri = credentials.token_uri
        @connection_options = connection_options
        @cache_key = [credentials.client_email, credentials.private_key_id, SCOPE, @token_uri]
      end

      def access_token
        TokenCache.fetch(@cache_key) || exchange
      end

      def invalidate(token)
        TokenCache.invalidate(@cache_key, token)
      end

      def client_email
        @credentials.client_email
      end

      def label
        "client_email=#{client_email}"
      end

      # The connection options can hold a proxy password, so they are never part of the inspect.
      def inspect
        "#<#{self.class} #{label}>"
      end

      private

      def exchange
        assertion = Jwt.encode(@credentials, @token_uri)
        response = post_assertion(assertion)
        data = NotifyFcm.parse_json_object(response.body) || {}
        token = data['access_token']
        unless response.status == 200 && token.is_a?(String) && !token.empty?
          text = NotifyFcm.filter_secrets(failure_text(response.status, data), [assertion])
          raise AuthenticationError, "OAuth token exchange failed: #{text}"
        end
        TokenProvider.validate!(token, 'OAuth token endpoint')
        TokenCache.store(@cache_key, token, expires_in(data))
      end

      def post_assertion(assertion)
        connection = Connection.new(@token_uri, @connection_options)
        begin
          connection.post('', HEADERS, "grant_type=#{GRANT_TYPE}&assertion=#{assertion}")
        ensure
          connection.close
        end
      end

      def failure_text(status, data)
        parts = [data['error'], data['error_description']].select { |part| part.is_a?(String) && !part.empty? }
        parts = parts.map { |part| NotifyFcm.utf8_text(part) }
        parts.empty? ? "HTTP #{status}" : parts.join(': ')
      end

      def expires_in(data)
        value = data['expires_in']
        value.is_a?(Integer) && value > 0 ? value : DEFAULT_EXPIRES_IN
      end
    end

    # Wraps a caller-supplied object responding to #call that returns an access token.
    class Callable
      def initialize(callable)
        @callable = callable
      end

      def access_token
        failure = nil
        token = begin
          @callable.call
        rescue StandardError => e
          failure = e
          nil
        end
        raise AuthenticationError.new("token_provider raised #{failure.class}", failure) unless failure.nil?
        raise AuthenticationError, 'token_provider must return a non-empty String' unless token.is_a?(String) && !token.empty?
        TokenProvider.validate!(token, 'token_provider')
      end

      # The caller owns the token lifecycle, so there is nothing to invalidate.
      def invalidate(_token)
        nil
      end

      def client_email
        nil
      end

      def label
        "token_provider=#{@callable.class}"
      end
    end
  end
end

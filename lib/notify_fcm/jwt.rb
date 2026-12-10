# frozen_string_literal: true

module NotifyFcm
  # Builds the RS256 JWT assertion exchanged for an OAuth access token.
  module Jwt
    BACKDATE = 30
    LIFETIME = 3600

    def self.encode(credentials, token_uri, now = Time.now)
      issued_at = now.to_i - BACKDATE
      header = { 'alg' => 'RS256', 'typ' => 'JWT' }
      header['kid'] = credentials.private_key_id unless credentials.private_key_id.nil?
      claims = { 'iss' => credentials.client_email, 'scope' => SCOPE, 'aud' => token_uri,
                 'iat' => issued_at, 'exp' => issued_at + LIFETIME }
      signing_input = "#{base64url(JSON.generate(header))}.#{base64url(JSON.generate(claims))}"
      "#{signing_input}.#{base64url(credentials.sign(signing_input))}"
    end

    def self.base64url(string)
      [string].pack('m0').tr('+/', '-_').delete('=')
    end
  end
end

# frozen_string_literal: true

require_relative 'test_helper'

class JwtTest < NotifyFcmTest
  NOW = Time.at(1_800_000_000)

  def decode(part)
    (part + '=' * (-part.size % 4)).tr('-_', '+/').unpack('m').first
  end

  def parts(assertion)
    assertion.split('.')
  end

  def test_NF_20_header_claims_and_signature
    creds = NotifyFcm::Credentials.load(account.to_h)
    header, claims, signature = parts(NotifyFcm::Jwt.encode(creds, 'https://oauth2.googleapis.com/token', NOW))
    assert_equal({ 'alg' => 'RS256', 'typ' => 'JWT', 'kid' => 'key-id-1' }, JSON.parse(decode(header)))
    assert_equal({ 'iss' => account.client_email, 'scope' => NotifyFcm::SCOPE,
                   'aud' => 'https://oauth2.googleapis.com/token',
                   'iat' => 1_800_000_000 - 30, 'exp' => 1_800_000_000 - 30 + 3600 }, JSON.parse(decode(claims)))
    assert account.key.public_key.verify(OpenSSL::Digest.new('SHA256'), decode(signature), "#{header}.#{claims}")
  end

  def test_NF_20_kid_is_omitted_without_a_private_key_id
    creds = NotifyFcm::Credentials.load(account.to_h('private_key_id' => nil))
    header = parts(NotifyFcm::Jwt.encode(creds, 'https://oauth2.googleapis.com/token', NOW)).first
    refute JSON.parse(decode(header)).key?('kid')
  end

  def test_NF_20_segments_are_unpadded_base64url
    creds = NotifyFcm::Credentials.load(account.to_h)
    assertion = NotifyFcm::Jwt.encode(creds, 'https://oauth2.googleapis.com/token')
    assert_match(/\A[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\z/, assertion)
  end
end

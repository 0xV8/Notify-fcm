# frozen_string_literal: true

require 'json'
require 'openssl'

# A service account with a runtime-generated RSA key, serialised the way Google issues it (PKCS#8).
class TestServiceAccount
  attr_reader :key, :client_email, :private_key_id, :project_id

  def self.shared_key
    @shared_key ||= OpenSSL::PKey::RSA.new(2048)
  end

  def self.other_key
    @other_key ||= OpenSSL::PKey::RSA.new(2048)
  end

  # PKCS#8 PrivateKeyInfo built through ASN.1, so that it works with every openssl version.
  def self.pkcs8_pem(rsa)
    algorithm = OpenSSL::ASN1::Sequence.new([OpenSSL::ASN1::ObjectId.new('rsaEncryption'), OpenSSL::ASN1::Null.new(nil)])
    info = OpenSSL::ASN1::Sequence.new([OpenSSL::ASN1::Integer.new(0), algorithm, OpenSSL::ASN1::OctetString.new(rsa.to_der)])
    body = [info.to_der].pack('m0').scan(/.{1,64}/).join("\n")
    "-----BEGIN PRIVATE KEY-----\n#{body}\n-----END PRIVATE KEY-----\n"
  end

  def initialize(options = {})
    @key = options.fetch(:key, self.class.shared_key)
    @client_email = options.fetch(:client_email, 'sender@test-project.iam.gserviceaccount.com')
    @private_key_id = options.fetch(:private_key_id, 'key-id-1')
    @project_id = options.fetch(:project_id, 'test-project')
  end

  def private_key_pem
    self.class.pkcs8_pem(@key)
  end

  # The JSON document as a Hash with String keys; +overrides+ replace fields (a nil value removes the field).
  def to_h(overrides = {})
    fields = { 'type' => 'service_account', 'project_id' => @project_id, 'private_key_id' => @private_key_id,
               'private_key' => private_key_pem, 'client_email' => @client_email }
    overrides.each { |name, value| fields[name.to_s] = value }
    fields.reject { |_name, value| value.nil? }
  end

  def to_json(overrides = {})
    JSON.generate(to_h(overrides))
  end
end

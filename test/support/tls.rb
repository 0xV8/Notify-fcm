# frozen_string_literal: true

require 'openssl'
require 'tempfile'

# A throw-away CA and a server certificate for 127.0.0.1, generated once per process.
module TestTls
  def self.ca_file
    build
    @ca_file.path
  end

  def self.server_context
    build
    context = OpenSSL::SSL::SSLContext.new
    context.cert = @server_cert
    context.key = @server_key
    context
  end

  def self.build
    return if @built
    ca_key = OpenSSL::PKey::RSA.new(2048)
    ca_cert = certificate('/CN=notify_fcm test CA', ca_key, nil, ca_key) do |factory|
      [factory.create_extension('basicConstraints', 'CA:TRUE', true),
       factory.create_extension('keyUsage', 'keyCertSign,cRLSign', true),
       factory.create_extension('subjectKeyIdentifier', 'hash', false)]
    end
    @server_key = OpenSSL::PKey::RSA.new(2048)
    @server_cert = certificate('/CN=127.0.0.1', @server_key, ca_cert, ca_key) do |factory|
      [factory.create_extension('basicConstraints', 'CA:FALSE', true),
       factory.create_extension('keyUsage', 'digitalSignature,keyEncipherment', true),
       factory.create_extension('extendedKeyUsage', 'serverAuth', false),
       factory.create_extension('subjectAltName', 'IP:127.0.0.1', false)]
    end
    @ca_file = Tempfile.new(['notify_fcm_ca', '.pem'])
    @ca_file.write(ca_cert.to_pem)
    @ca_file.flush
    @built = true
  end

  def self.certificate(subject, key, issuer_cert, issuer_key)
    cert = OpenSSL::X509::Certificate.new
    cert.version = 2
    cert.serial = rand(1..2**32)
    cert.subject = OpenSSL::X509::Name.parse(subject)
    cert.issuer = issuer_cert ? issuer_cert.subject : cert.subject
    cert.public_key = key.public_key
    cert.not_before = Time.now - 3600
    cert.not_after = Time.now + 24 * 3600
    factory = OpenSSL::X509::ExtensionFactory.new
    factory.subject_certificate = cert
    factory.issuer_certificate = issuer_cert || cert
    yield(factory).each { |extension| cert.add_extension(extension) }
    cert.sign(issuer_key, OpenSSL::Digest.new('SHA256'))
    cert
  end
end

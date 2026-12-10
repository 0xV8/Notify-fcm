# frozen_string_literal: true

require 'openssl'
require 'fileutils'
require 'tempfile'
require 'tmpdir'

# A throw-away CA and a server certificate for 127.0.0.1, generated once per process.
module TestTls
  # The store the gem builds from ca_file (NF-56), for Connection and the token provider, which take a store.
  def self.cert_store
    NotifyFcm::Connection.build_store(ca_file, nil)
  end

  def self.ca_file
    build
    @ca_file.path
  end

  def self.ca_cert
    build
    @ca_cert
  end

  # A directory of CA certificates in OpenSSL's hashed-name layout, as ca_path expects it.
  def self.ca_path
    build
    @ca_path ||= begin
      directory = Dir.mktmpdir('notify_fcm_ca')
      File.write(File.join(directory, format('%08x.0', @ca_cert.subject.hash)), @ca_cert.to_pem)
      at_exit { FileUtils.remove_entry(directory) }
      directory
    end
  end

  # RFC 7919 ffdhe2048 (a safe prime, generator 2). Servers without DH parameters print "using default DH parameters."
  # under ruby -w on Ruby 2.0 to 2.3.
  FFDHE2048_PRIME = (
    'FFFFFFFFFFFFFFFFADF85458A2BB4A9AAFDC5620273D3CF1D8B9C583CE2D3695A9E13641146433FBCC939DCE249B3EF97D2FE363630C75D8' \
    'F681B202AEC4617AD3DF1ED5D5FD65612433F51F5F066ED0856365553DED1AF3B557135E7F57C935984F0C70E0E68B77E2A689DAF3EFE872' \
    '1DF158A136ADE73530ACCA4F483A797ABC0AB182B324FB61D108A94BB2C8E3FBB96ADAB760D7F4681D4F42A3DE394DF4AE56EDE76372BB19' \
    '0B07A7C8EE0A6D709E02FCE1CDF7E2ECC03404CD28342F619172FE9CE98583FF8E4F1232EEF28183C3FE3B1B4C6FAD733BB5FCBC2EC22005' \
    'C58EF1837D1683B2C6F34A26C1B2EFFA886B423861285C97FFFFFFFFFFFFFFFF'
  ).freeze

  def self.dh_params
    @dh_params ||= begin
      sequence = OpenSSL::ASN1::Sequence.new([OpenSSL::ASN1::Integer.new(OpenSSL::BN.new(FFDHE2048_PRIME, 16)),
                                              OpenSSL::ASN1::Integer.new(2)])
      OpenSSL::PKey::DH.new(sequence.to_der)
    end
  end

  def self.server_context
    build
    context = OpenSSL::SSL::SSLContext.new
    context.cert = @server_cert
    context.key = @server_key
    set_dh_parameters(context)
    context
  end

  def self.set_dh_parameters(context)
    dh = dh_params
    if context.respond_to?(:tmp_dh=)
      context.tmp_dh = dh
    elsif context.respond_to?(:tmp_dh_callback=)
      context.tmp_dh_callback = proc { dh }
    end
  end

  def self.build
    return if defined?(@built) && @built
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
    @ca_cert = ca_cert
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

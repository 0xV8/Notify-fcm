# frozen_string_literal: true

require 'openssl'

# RSA keys for the tests. On Ruby 2.0 key generation runs without the GVL, and an interrupt to the main thread
# (Thread#wakeup from another thread) aborts it with OpenSSL::PKey::RSAError "BN lib". The key is generated in a
# short-lived thread, which the main thread's interrupts do not reach, and the generation is retried on RSAError.
module TestKeys
  ATTEMPTS = 5

  def self.rsa(bits = 2048)
    attempts = 0
    begin
      attempts += 1
      Thread.new { OpenSSL::PKey::RSA.new(bits) }.value
    rescue OpenSSL::PKey::RSAError
      retry if attempts < ATTEMPTS
      raise
    end
  end
end

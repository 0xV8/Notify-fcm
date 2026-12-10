# frozen_string_literal: true

require_relative 'test_helper'

class ErrorsTest < NotifyFcmTest
  def test_NF_70_hierarchy
    assert_operator NotifyFcm::Error, :<, StandardError
    [NotifyFcm::ConfigurationError, NotifyFcm::InvalidMessageError, NotifyFcm::AuthenticationError,
     NotifyFcm::TransportError, NotifyFcm::RequestError].each do |klass|
      assert_operator klass, :<, NotifyFcm::Error
    end
    assert_operator NotifyFcm::LegacyApiKeyError, :<, NotifyFcm::ConfigurationError
  end

  def test_NF_70_original_and_message
    cause = RuntimeError.new('low level')
    error = NotifyFcm::TransportError.new('boom', cause)
    assert_equal 'boom', error.message
    assert_same cause, error.original
    assert_nil NotifyFcm::Error.new('plain').original
  end

  def test_NF_70_request_error_carries_the_result
    result = NotifyFcm::Result.new(429, '{}', {}, 'token', 'x')
    error = NotifyFcm::RequestError.new('stopped', result)
    assert_same result, error.result
    assert_nil NotifyFcm::RequestError.new.result
  end
end

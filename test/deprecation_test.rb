# frozen_string_literal: true

require_relative 'test_helper'

class DeprecationTest < NotifyFcmTest
  def test_NF_88_warn_once_prints_a_key_once
    output = capture_stderr do
      3.times { NotifyFcm::Deprecation.warn_once(:k, 'first message') }
      NotifyFcm::Deprecation.warn_once(:other, 'second message')
    end
    assert_equal 1, output.scan('first message').size
    assert_equal 1, output.scan('second message').size
  end

  def test_NF_88_reset_allows_printing_again
    output = capture_stderr do
      NotifyFcm::Deprecation.warn_once(:k, 'again')
      NotifyFcm::Deprecation.reset!
      NotifyFcm::Deprecation.warn_once(:k, 'again')
    end
    assert_equal 2, output.scan('again').size
  end

  def test_NF_88_warn_once_is_thread_safe
    output = capture_stderr do
      Array.new(8) { Thread.new { NotifyFcm::Deprecation.warn_once(:race, 'raced') } }.each(&:join)
    end
    assert_equal 1, output.scan('raced').size
  end

  def test_warn_always_prints
    output = capture_stderr { 2.times { NotifyFcm::Deprecation.warn('every time') } }
    assert_equal 2, output.scan('every time').size
  end
end

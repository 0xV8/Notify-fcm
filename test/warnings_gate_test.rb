# frozen_string_literal: true

require_relative 'test_helper'
require 'open3'
require 'rbconfig'

# CC-23: the warnings gate fails the run when a test has replaced Warning.warn without chaining to its recorder.
class WarningsGateTest < NotifyFcmTest
  HELPER = File.expand_path('test_helper.rb', __dir__)

  # Runs a one-test suite under the gate; returns [stderr, exit status].
  def run_gated(body)
    script = "require #{HELPER.inspect}\nclass GateProbe < Minitest::Test\n  def test_probe\n#{body}\n    assert true\n  end\nend\n"
    with_tempfile(script) do |path|
      _out, errors, status = Open3.capture3({ 'WARNINGS_GATE' => '1', 'COVERAGE' => nil }, RbConfig.ruby, '-w', path)
      return [errors, status.exitstatus]
    end
  end

  def require_warning_hook
    skip 'this Ruby has no Warning.warn to hook (the gate needs Ruby 2.4 or later)' unless defined?(::Warning) && ::Warning.respond_to?(:warn)
  end

  def test_CC_23_the_gate_passes_when_the_recorder_is_installed_and_fails_when_a_test_removes_it
    require_warning_hook
    errors, status = run_gated('')
    assert_equal 0, status, errors
    errors, status = run_gated('    Warning.define_singleton_method(:warn) { |*_arguments, **_options| nil }')
    assert_equal 1, status
    assert_includes errors, 'recorder is no longer installed'
  end

  def test_CC_23_the_gate_still_fails_on_a_lib_warning_and_ignores_deprecation_notices
    require_warning_hook
    lib_warning = "    Warning.warn(\"#{LIB_DIR}fake.rb:1: warning: from lib\\n\")"
    errors, status = run_gated(lib_warning)
    assert_equal 1, status
    assert_includes errors, '1 warning(s) from lib/'
    notice = "    Warning.warn(\"#{LIB_DIR}fake.rb:1: warning: DEPRECATION: expected\\n\")"
    assert_equal 0, run_gated(notice).last
  end

  # capture_stderr drops exactly the standard library's @npn_* warnings of Ruby 2.1 and 2.2; any other line stays.
  def test_CC_23_capture_stderr_drops_only_the_standard_librarys_npn_warnings
    libdir = RbConfig::CONFIG['rubylibdir']
    npn = "#{libdir}/net/http.rb:1: warning: instance variable @npn_protocols not initialized\n" \
          "#{libdir}/openssl/ssl.rb:2: warning: instance variable @npn_select_cb not initialized\n"
    kept = "#{LIB_DIR}legacy.rb:3: warning: instance variable @npn_protocols not initialized extra\n" \
           "#{LIB_DIR}legacy.rb:4: warning: instance variable @other not initialized\n" \
           "#{LIB_DIR}legacy.rb:5: warning: from lib\n" \
           "#{LIB_DIR}legacy.rb:6: warning: instance variable @npn_protocols not initialized\n" \
           "NOTIFY_FCM notice text #{libdir}/net/http.rb:7: warning: instance variable @npn_protocols not initialized\n" \
           "#{libdir}/openssl/ssl.rb:8: warning: instance variable @npn_select_cb not initialized[notify_fcm] NOTICE: glued\n" \
           "plain output\n"
    assert_equal '', capture_stderr { $stderr.print npn }
    assert_equal kept, capture_stderr { $stderr.print npn + kept }
  end
end

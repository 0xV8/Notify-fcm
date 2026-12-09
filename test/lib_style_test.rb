# frozen_string_literal: true

require_relative 'test_helper'

# Static guards for the Ruby 2.0 -> 4.0 rules of the contract (CC-2, CC-3, CC-5, CC-21).
class LibStyleTest < NotifyFcmTest
  FILES = Dir[File.expand_path('../lib/**/*.rb', __dir__)].sort

  BANNED = {
    'safe navigation' => /&\./,
    'squiggly heredoc' => /<<~/,
    'unary plus on a string' => /\(\+['"]|\s\+['"][^'"]*['"]\s*$/,
    'Array#to_h' => /\.to_h\b/,
    'transform_keys/values' => /\.transform_(?:keys|values)/,
    'Hash#slice/except/dig' => /\.(?:slice|except|dig)\(/,
    'filter_map' => /\.filter_map/,
    'sum' => /\.sum\b/,
    'match?' => /\.match\?/,
    'unpack1' => /\.unpack1/,
    'delete_prefix/suffix' => /\.delete_(?:prefix|suffix)/,
    'scrub' => /\.scrub/,
    'then/yield_self' => /\.(?:then|yield_self)\b/,
    'clamp' => /\.clamp\(/,
    'Process.clock_gettime' => /clock_gettime/,
    'Exception#cause' => /\.cause\b/,
    'full_message' => /full_message/,
    'private def' => /private\s+def\b/,
    'Set' => /\bSet\.new|require ['"]set['"]/,
    'removed Net::HTTP constants' => /HTTPServerException|HTTPClientException/,
    'File.exists?' => /File\.exists\?/,
    'URI.escape' => /URI\.(?:escape|encode)\b/,
    'Fixnum/Bignum' => /\b(?:Fixnum|Bignum)\b/,
    'version conditionals' => /RUBY_VERSION|RUBY_ENGINE|Gem::Version/,
    'nocov' => /nocov/,
    'required keyword arguments' => /def [^\n]*\b[a-z_]+:\s*[,)]/
  }.freeze

  def test_CC_3_every_lib_file_starts_with_the_frozen_string_literal_comment
    refute_empty FILES
    wrong = FILES.reject { |file| File.open(file, &:readline) == "# frozen_string_literal: true\n" }
    assert_empty wrong
  end

  def test_CC_2_banned_constructs_are_absent
    FILES.each do |file|
      violations = []
      File.readlines(file).each_with_index do |line, index|
        code = line.sub(/#.*\z/, '')
        BANNED.each { |name, pattern| violations << "#{name} at line #{index + 1}" if code =~ pattern }
      end
      assert_empty violations, File.basename(file)
    end
  end

  def test_CC_2_no_rescue_or_ensure_directly_inside_do_end_blocks
    FILES.each do |file|
      violations = []
      stack = []
      File.readlines(file).each_with_index do |line, index|
        code = line.strip
        stack.push(:do) if code =~ /\bdo(?:\s*\|[^|]*\|)?\s*$/
        stack.push(:begin) if code =~ /\A(?:begin|def|if|unless|case|while|until|class|module)\b/ || code =~ /=\s*(?:begin|if|case)\b/
        violations << "line #{index + 1}" if code =~ /\A(?:rescue|ensure)\b/ && stack.last != :begin
        stack.pop if code =~ /\Aend\b/
      end
      assert_empty violations, File.basename(file)
    end
  end

  def test_NF_A2_requiring_the_gem_without_rubygems_loads_queue_and_condition_variable
    lib = File.expand_path('../lib', __dir__)
    script = 'require "notify_fcm"; exit(defined?(Queue) && defined?(ConditionVariable) && defined?(Mutex) ? 0 : 1)'
    assert system(RbConfig.ruby, '--disable-gems', '-I', lib, '-e', script), 'require failed without rubygems'
  end
end

# frozen_string_literal: true

require_relative 'test_helper'

class TokenCacheTest < NotifyFcmTest
  KEY = ['a@x', 'kid', NotifyFcm::SCOPE, 'https://t'].freeze
  NOW = Time.at(1_800_000_000)

  def test_NF_22_miss_then_hit
    assert_nil NotifyFcm::TokenCache.fetch(KEY, NOW)
    assert_equal 'tok', NotifyFcm::TokenCache.store(KEY, 'tok', 3600, NOW)
    assert_equal 'tok', NotifyFcm::TokenCache.fetch(KEY, NOW + 10)
  end

  def test_NF_22_entry_expires_five_minutes_early_for_long_lifetimes
    NotifyFcm::TokenCache.store(KEY, 'tok', 3600, NOW)
    assert_equal 'tok', NotifyFcm::TokenCache.fetch(KEY, NOW + 3299)
    assert_nil NotifyFcm::TokenCache.fetch(KEY, NOW + 3301)
  end

  def test_NF_22_margin_is_half_the_lifetime_for_short_lifetimes
    NotifyFcm::TokenCache.store(KEY, 'tok', 100, NOW)
    assert_equal 'tok', NotifyFcm::TokenCache.fetch(KEY, NOW + 49)
    assert_nil NotifyFcm::TokenCache.fetch(KEY, NOW + 51)
  end

  def test_NF_22_keys_are_independent
    NotifyFcm::TokenCache.store(KEY, 'one', 3600, NOW)
    assert_nil NotifyFcm::TokenCache.fetch(KEY + ['other'], NOW)
  end

  def test_NF_22_invalidate_removes_only_the_matching_token
    NotifyFcm::TokenCache.store(KEY, 'new', 3600, NOW)
    NotifyFcm::TokenCache.invalidate(KEY, 'old')
    assert_equal 'new', NotifyFcm::TokenCache.fetch(KEY, NOW)
    NotifyFcm::TokenCache.invalidate(KEY, 'new')
    assert_nil NotifyFcm::TokenCache.fetch(KEY, NOW)
  end

  def test_NF_22_invalidate_of_an_unknown_key_is_harmless
    NotifyFcm::TokenCache.invalidate(KEY, 'x')
    assert_nil NotifyFcm::TokenCache.fetch(KEY, NOW)
  end

  def test_clear_empties_the_cache
    NotifyFcm::TokenCache.store(KEY, 'tok', 3600, NOW)
    NotifyFcm::TokenCache.clear
    assert_nil NotifyFcm::TokenCache.fetch(KEY, NOW)
  end

  def test_NF_22_concurrent_use
    threads = Array.new(8) do |index|
      Thread.new do
        50.times { |step| NotifyFcm::TokenCache.store(KEY + [index], "t#{step}", 3600, NOW) }
        NotifyFcm::TokenCache.fetch(KEY + [index], NOW)
      end
    end
    assert_equal(['t49'] * 8, threads.map(&:value))
  end
end

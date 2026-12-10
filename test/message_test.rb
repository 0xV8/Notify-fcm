# frozen_string_literal: true

require_relative 'test_helper'

class MessageTest < NotifyFcmTest
  def single(hash)
    NotifyFcm::Message.new(hash).single!
  end

  def body_of(message, validate_only = false, token = nil)
    JSON.parse(message.envelope(validate_only, token))
  end

  def test_NF_40_input_is_deep_copied_with_string_keys_and_never_mutated
    input = { token: 'abc', notification: { title: String.new('T'), 'body' => 'B' }, data: { k: 'v' },
              android: { notification: { tag: ['x', { y: 'z' }] } } }
    snapshot = Marshal.load(Marshal.dump(input))
    message = single(input)
    assert_equal snapshot, input
    sent = body_of(message)['message']
    assert_equal({ 'title' => 'T', 'body' => 'B' }, sent['notification'])
    assert_equal({ 'k' => 'v' }, sent['data'])
    assert_equal [['x', { 'y' => 'z' }]], [sent['android']['notification']['tag']]
    input[:notification][:title] << '!'
    assert_equal 'T', body_of(message)['message']['notification']['title']
  end

  def test_NF_40_input_must_be_a_hash
    ['text', nil, [1]].each do |input|
      assert_raises(NotifyFcm::InvalidMessageError) { NotifyFcm::Message.new(input) }
    end
  end

  def test_NF_41_exactly_one_target_for_deliver
    { 'token' => 'a', 'fid' => 'b', 'topic' => 'c', 'condition' => "'a' in topics" }.each do |type, value|
      assert_equal [type, value], single(type => value).target
    end
    assert_raises(NotifyFcm::InvalidMessageError) { single('notification' => {}) }
    assert_raises(NotifyFcm::InvalidMessageError) { single('token' => 'a', 'topic' => 'b') }
  end

  def test_NF_41_targets_must_be_non_empty_strings
    [nil, '', 5, ['a']].each do |value|
      assert_raises(NotifyFcm::InvalidMessageError) { single('token' => value) }
    end
  end

  def test_NF_41_deliver_all_forbids_any_target
    %w[token fid topic condition].each do |type|
      assert_raises(NotifyFcm::InvalidMessageError) { NotifyFcm::Message.new(type => 'x').batch! }
    end
    assert_kind_of NotifyFcm::Message, NotifyFcm::Message.new('notification' => { 'title' => 'T' }).batch!
  end

  def test_NF_42_topic_prefix_is_removed_and_the_rest_validated
    assert_equal ['topic', 'news'], single('topic' => '/topics/news').target
    assert_equal 'a-b_c.d~e%f1', single('topic' => 'a-b_c.d~e%f1').target.last
    ['/topics/', 'bad topic', 'a/b', '/topics/x y'].each do |topic|
      assert_raises(NotifyFcm::InvalidMessageError, topic) { single('topic' => topic) }
    end
    assert_equal 'news', body_of(single('topic' => '/topics/news'))['message']['topic']
  end

  def test_NF_43_data_values_must_be_strings
    assert_kind_of NotifyFcm::Message, single('token' => 't', 'data' => { 'a' => 'b' })
    assert_kind_of NotifyFcm::Message, single('token' => 't', 'data' => nil)
    [{ 'a' => 1 }, { 'a' => nil }, { 'a' => { 'b' => 'c' } }, 'text', ['a']].each do |data|
      assert_raises(NotifyFcm::InvalidMessageError) { single('token' => 't', 'data' => data) }
    end
  end

  def test_NF_43_android_data_and_webpush_data_are_string_maps
    %w[android webpush].each do |platform|
      assert single('token' => 't', platform => { 'data' => { 'a' => 'b' } })
      assert single('token' => 't', platform => { 'ttl' => '1s' }) # no data
      ['x', { 'a' => 1 }, { 'a' => nil }, ['a']].each do |bad|
        error = assert_raises(NotifyFcm::InvalidMessageError, bad.inspect) { single('token' => 't', platform => { 'data' => bad }) }
        assert_includes error.message, "#{platform}.data"
      end
    end
    assert single('token' => 't', 'android' => 'not a hash') # other checks are FCM's
  end

  def test_NF_43_reserved_top_level_data_keys_are_rejected_and_named
    ['from', 'message_type', 'google.c.a', 'google.', 'gcm.notification.title', 'gcm.notification.'].each do |key|
      error = assert_raises(NotifyFcm::ReservedDataKeyError, key) { single('token' => 't', 'data' => { key => 'v' }) }
      assert_includes error.message, key.inspect
    end
    ['fromage', 'message_types', 'googled', 'gcm.other', 'a.google.b'].each do |key|
      assert single('token' => 't', 'data' => { key => 'v' }), key
    end
    assert single('token' => 't', 'android' => { 'data' => { 'from' => 'v' } }) # only the top-level map is reserved
  end

  def test_NF_43_every_data_map_is_a_string_map_and_the_error_names_the_field_and_the_key
    %w[data android.data android_v2.data androidV2.data webpush.data].each do |path|
      message = lambda do |data|
        parts = path.split('.')
        parts.size == 1 ? { 'token' => 't', 'data' => data } : { 'token' => 't', parts[0] => { 'data' => data } }
      end
      assert single(message.call('k' => 'v')), path
      error = assert_raises(NotifyFcm::InvalidMessageError, path) { single(message.call('k' => 'v', 'count' => 5)) }
      assert_includes error.message, path
      assert_includes error.message, '"count"'
      error = assert_raises(NotifyFcm::InvalidMessageError, path) { single(message.call(%w[not a hash])) }
      assert_includes error.message, path
    end
  end

  def test_NF_44_android_and_android_v2_conflict
    assert_raises(NotifyFcm::InvalidMessageError) { single('token' => 't', 'android' => {}, 'android_v2' => {}) }
    assert_kind_of NotifyFcm::Message, single('token' => 't', 'android' => {})
    assert_kind_of NotifyFcm::Message, single('token' => 't', 'android_v2' => {})
  end

  def test_NF_44_android_cannot_be_combined_with_either_spelling_of_android_v2
    %w[android_v2 androidV2].each do |spelling|
      assert_raises(NotifyFcm::InvalidMessageError, spelling) { single('token' => 't', 'android' => {}, spelling => {}) }
      assert single('token' => 't', spelling => {})
    end
  end

  def test_NF_52_the_envelope_puts_the_target_in_the_given_field
    message = NotifyFcm::Message.new('notification' => { 'title' => 'T' }).batch!
    assert_equal({ 'notification' => { 'title' => 'T' }, 'fid' => 'abc' }, JSON.parse(message.envelope(false, 'abc', 'fid'))['message'])
  end

  def test_NF_51_envelope_wraps_the_message_and_adds_validate_only_when_asked
    message = single('token' => 't')
    assert_equal({ 'message' => { 'token' => 't' } }, body_of(message))
    assert_equal({ 'message' => { 'token' => 't' }, 'validate_only' => true }, body_of(message, true))
  end

  def test_NF_52_batch_envelope_adds_the_token_without_changing_the_message
    message = NotifyFcm::Message.new('notification' => { 'title' => 'T' }).batch!
    assert_equal 'a', body_of(message, false, 'a')['message']['token']
    assert_equal 'b', body_of(message, false, 'b')['message']['token']
    refute body_of(message).fetch('message').key?('token')
  end

  def test_NF_40_every_string_in_the_copy_is_utf8
    input = { 'token' => 't', 'notification' => { 'title' => "caf\xC3\xA9".dup.force_encoding('ASCII-8BIT'),
                                                  "k\xC3\xA9".dup.force_encoding('BINARY') => 'v' },
              'data' => { 'a' => "caf\u00e9".encode('UTF-16LE'), 'b' => 'x'.encode('ISO-8859-1') } }
    sent = body_of(single(input))['message']
    assert_equal "caf\u00e9", sent['notification']['title']
    assert_equal 'v', sent['notification']["k\u00e9"]
    assert_equal({ 'a' => "caf\u00e9", 'b' => 'x' }, sent['data'])
    assert_equal Encoding::ASCII_8BIT, input['notification']['title'].encoding
  end

  def test_NF_40_text_that_is_not_valid_utf8_is_rejected_without_a_cause
    bad = ["\xff\xfe", "\xff".dup.force_encoding('BINARY'), "\x81".dup.force_encoding('Windows-1252'),
           "\xff".dup.force_encoding('UTF-16LE')]
    bad.each do |text|
      [{ 'notification' => { 'title' => text } }, { 'notification' => { text => 'v' } }].each do |fields|
        error = assert_raises(NotifyFcm::InvalidMessageError, text.encoding.to_s) { NotifyFcm::Message.new(fields) }
        assert_equal 'message text must be valid UTF-8', error.message
        assert_nil error.cause if error.respond_to?(:cause)
      end
    end
  end

  def test_NF_40_values_json_cannot_generate_are_invalid_messages
    error = assert_raises(NotifyFcm::InvalidMessageError) { single('token' => 't', 'x' => Float::NAN).envelope(false) }
    assert_nil error.cause if error.respond_to?(:cause)
  end

  def test_messages_that_cannot_be_serialised_are_rejected_without_a_cause
    bad = { 'token' => 't', 'notification' => { 'title' => "\xff\xfe" } }
    error = assert_raises(NotifyFcm::InvalidMessageError) { single(bad).envelope(false) }
    assert_nil error.cause if error.respond_to?(:cause)
    assert_raises(NotifyFcm::InvalidMessageError) { NotifyFcm::Message.new('notification' => { 'title' => "\xff" }).batch! }
  end
end

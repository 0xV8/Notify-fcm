# frozen_string_literal: true

require_relative 'test_helper'

# NF-40: a message is copied at most 100 levels deep (json's default max_nesting); a deeper or cyclic message is an
# InvalidMessageError, never a SystemStackError. Checked for the Client, for the helper that the facade shares and for
# the facade itself.
class MessageDepthTest < NotifyFcmTest
  include LegacyFacadeSetup

  def nested(levels, leaf = 'x')
    levels.times.inject(leaf) { |inner, _| [inner] }
  end

  def hash_nested(levels)
    levels.times.inject('x') { |inner, _| { 'k' => inner } }
  end

  def cyclic_hash
    hash = { 'a' => 1 }
    hash['self'] = hash
    hash
  end

  def cyclic_array
    list = [1]
    list << list
    list
  end

  def test_NF_40_exactly_100_levels_are_accepted_as_json_accepts_them_and_101_are_refused
    [method(:nested), method(:hash_nested)].each do |build|
      problems = []
      copy = NotifyFcm::Message.deep_utf8(build.call(100)) { |kind| problems << kind }
      assert_empty problems
      assert JSON.generate(copy), 'json accepts 100 levels too'
      NotifyFcm::Message.deep_utf8(build.call(101)) { |kind| problems << kind }
      assert_equal [:depth], problems
      assert_raises(JSON::NestingError) { JSON.generate(build.call(101)) }
    end
  end

  def test_NF_40_a_cyclic_or_very_deep_structure_is_refused_without_overflowing_the_stack
    [cyclic_hash, cyclic_array, nested(5000), hash_nested(5000)].each do |value|
      problems = []
      NotifyFcm::Message.deep_utf8(value) { |kind| problems << kind }
      assert_equal [:depth], problems.uniq
    end
  end

  def test_NF_40_the_client_refuses_deep_and_cyclic_messages_with_an_invalid_message_error
    client = build_client(@emulator)
    cases = { 'cyclic hash in android' => { 'android' => cyclic_hash }, 'cyclic message' => nil,
              '5000 deep' => { 'android' => { 'x' => nested(5000) } }, '101 deep' => { 'android' => { 'x' => nested(99) } } }
    message = { 'notification' => { 'title' => 'T' } }
    cyclic = message.dup
    cyclic['self'] = cyclic
    cases['cyclic message'] = cyclic
    cases.each do |name, extra|
      body = name == 'cyclic message' ? extra : message.merge(extra)
      error = assert_raises(NotifyFcm::InvalidMessageError, name) { client.deliver(body.merge('token' => 'ok-1')) }
      assert_includes error.message, 'nested', name
      assert_raises(NotifyFcm::InvalidMessageError, name) { client.deliver_all(['ok-1'], body) }
    end
    assert_empty @emulator.send_requests
  end

  # A leaf that opens one more level when it is serialised shares the generator's depth count, so 100 container levels
  # plus such a leaf are 102 levels in the request body and must be refused.
  class OpeningLeaf
    def to_json(state = nil, *)
      { 'leaf' => 1 }.to_json(state)
    end
  end

  def test_NF_40_a_leaf_that_opens_a_level_when_serialised_counts_towards_the_limit
    client = build_client(@emulator)
    message = { 'token' => 'ok-1', 'android' => { 'x' => nested(98, OpeningLeaf.new) } } # 100 container levels
    error = assert_raises(NotifyFcm::InvalidMessageError) { client.deliver(message) }
    assert_includes error.message, 'serialised'
    assert_empty @emulator.send_requests
    fits = { 'token' => 'ok-1', 'android' => { 'x' => nested(97, OpeningLeaf.new) } }
    assert client.deliver(fits).success?
  end

  def test_NF_40_a_message_of_exactly_100_levels_is_sent_and_101_levels_are_refused_by_deliver_and_deliver_all
    client = build_client(@emulator)
    exact = { 'android' => { 'x' => nested(98) } } # 100 levels in the message, 101 in the request body
    assert client.deliver(exact.merge('token' => 'ok-1')).success?
    assert_nil client.deliver_all(['ok-1'], exact).error
    over = { 'android' => { 'x' => nested(99) } }
    assert_raises(NotifyFcm::InvalidMessageError) { client.deliver(over.merge('token' => 'ok-1')) }
    assert_raises(NotifyFcm::InvalidMessageError) { client.deliver_all(['ok-1'], over) }
    assert_equal 2, @emulator.send_requests.size
  end

  # S-A: a structure that points back to a parent more than once must be refused at once (the copy used to take
  # exponential time: 11.8 s at 22 levels).
  def back_reference_hash(levels)
    root = {}
    node = root
    levels.times do
      child = { 'up1' => node, 'up2' => node }
      node['down'] = child
      node = child
    end
    root
  end

  def back_reference_array(levels)
    root = []
    node = root
    levels.times do
      child = [node, node]
      node << child
      node = child
    end
    root
  end

  def self_reference_fan_out
    hash = {}
    22.times { |index| hash["self#{index}"] = hash }
    hash
  end

  def within(seconds)
    started = Time.now
    yield
    assert_operator Time.now - started, :<, seconds, 'the check must stop at the first problem'
  end

  def test_NF_40_back_references_are_refused_at_once_through_a_hash_and_through_an_array
    [back_reference_hash(30), back_reference_array(30), self_reference_fan_out].each do |value|
      problems = []
      within(2) { NotifyFcm::Message.deep_utf8(value) { |kind| problems << kind } }
      assert_equal [:depth], problems
    end
    within(2) do
      assert_raises(NotifyFcm::InvalidMessageError) { build_client(@emulator).deliver('token' => 'ok-1', 'android' => back_reference_hash(30)) }
    end
  end

  class CountingHash < Hash
    attr_reader :visits

    def each(&block)
      @visits = visits.to_i + 1
      super
    end
  end

  def test_NF_40_a_container_that_is_already_on_the_current_path_is_a_cycle_found_on_its_second_visit
    hash = CountingHash.new
    hash['self'] = hash
    problems = []
    NotifyFcm::Message.deep_utf8(hash) { |kind| problems << kind }
    assert_equal [:depth], problems
    assert_equal 1, hash.visits, 'the copy must not follow the cycle down to the depth limit'
  end

  def test_NF_83_a_self_referencing_fan_out_in_data_is_refused_at_once_by_the_facade
    fcm = legacy('API-KEY')
    fcm.data = self_reference_fan_out
    within(2) { assert_equal({ status: 'failed', response: 'Json Fields are invalid' }, fcm.send_notification(['ok-1'])) }
    assert_empty @emulator.send_requests
  end

  def test_NF_40_a_shared_sub_structure_without_a_cycle_is_accepted
    shared = { 'a' => [1, 2], 'b' => 'text' }
    value = { 'first' => shared, 'second' => shared, 'list' => [shared, shared] }
    problems = []
    copy = NotifyFcm::Message.deep_utf8(value) { |kind| problems << kind }
    assert_empty problems
    assert_equal value, copy
    assert build_client(@emulator).deliver('token' => 'ok-1', 'android' => { 'x' => value }).success?
  end

  def test_NF_83_the_facade_answers_json_fields_are_invalid_for_cyclic_and_deep_data
    fcm = legacy('API-KEY')
    [cyclic_hash, { 'a' => cyclic_array }, { 'a' => nested(5000) }, { 'a' => nested(101) }].each do |data|
      fcm.data = data
      assert_equal({ status: 'failed', response: 'Json Fields are invalid' }, fcm.send_notification(['ok-1']), data.keys.inspect)
    end
    assert_empty @emulator.send_requests
  end

  def test_NF_83_a_data_value_exactly_100_levels_deep_is_sent_as_json_does
    fcm = legacy('API-KEY')
    fcm.data = { 'deep' => nested(100) }
    assert_equal 'success', fcm.send_notification(['ok-1'])[:status]
    assert_equal nested(100), JSON.parse(sent['data']['deep'], max_nesting: 101)
  end
end

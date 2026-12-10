# frozen_string_literal: true

require_relative 'test_helper'
require 'pp'

# NF-13: no object the gem creates shows the proxy password, the access token or the private key in its inspect.
class SecretsInspectTest < NotifyFcmTest
  PASSWORD = 's3cr3t-pass'

  # Every object reachable from +root+ through instance variables, Hash values and Array elements.
  def reachable(root)
    seen = {}
    queue = [root]
    until queue.empty?
      object = queue.shift
      next if seen.key?(object.object_id) || object.is_a?(Module)
      seen[object.object_id] = object
      case object
      when Hash then queue.concat(object.keys + object.values)
      when Array, Struct then queue.concat(object.to_a)
      else queue.concat(object.instance_variables.map { |name| object.instance_variable_get(name) })
      end
    end
    seen.values
  end

  def gem_objects(root)
    reachable(root).select { |object| object.class.name.to_s =~ /\A(NotifyFcm|NOTIFY_FCM)/ }
  end

  def test_NF_13_no_inspect_of_the_client_or_anything_it_holds_shows_a_secret
    emulator = start_emulator
    proxy = start_proxy
    client = build_client(emulator, proxy: proxy.url("user:#{PASSWORD}"), concurrency: 2)
    assert client.deliver('token' => 'ok-1').success? # leaves an idle pooled connection and a cached token
    secrets = emulator.issued_tokens + [PASSWORD, emulator.account.to_h['private_key'].lines[1].strip]
    objects = gem_objects(client) # includes the idle connection and its pool entry
    session = NotifyFcm::Client::Session.new(client.instance_variable_get(:@pool).take, emulator.issued_tokens.first)
    job = NotifyFcm::Client::Job.new(%w[ok-1], nil, 'token', emulator.issued_tokens.first)
    objects += [session, job]
    classes = objects.map { |object| object.class.name }
    ['NotifyFcm::Client', 'NotifyFcm::Connection', 'NotifyFcm::ConnectionPool', 'NotifyFcm::ConnectionPool::Entry',
     'NotifyFcm::TokenProvider::ServiceAccount', 'NotifyFcm::Client::Session', 'NotifyFcm::Client::Job'].each do |name|
      assert_includes classes, name
    end
    objects.each do |object|
      [object.inspect, PP.pp(object, String.new), object.to_s].each do |text|
        secrets.each { |secret| refute_includes text, secret, "#{object.class} must not show a secret" }
      end
    end
  end

  def test_NF_13_the_facade_and_its_errors_show_no_proxy_password
    emulator = start_emulator
    proxy = start_proxy
    fcm = nil
    capture_stderr do
      fcm = NOTIFY_FCM.new(emulator.account.to_h, endpoint: emulator.url, token_uri: emulator.token_uri,
                                                  ca_file: TestTls.ca_file, http_proxyaddr: '127.0.0.1',
                                                  http_proxyport: proxy.port, http_proxyuser: 'user',
                                                  http_proxypass: PASSWORD)
    end
    fcm.body = 'B'
    assert_equal 'success', fcm.send_notification(['ok-1'])[:status]
    assert(gem_objects(fcm).size >= 5)
    gem_objects(fcm).each { |object| refute_includes object.inspect, PASSWORD, object.class.to_s }
    refute_includes PP.pp(fcm, String.new), PASSWORD
  end
end

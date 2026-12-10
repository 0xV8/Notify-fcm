# frozen_string_literal: true

require_relative 'test_helper'

class ConnectionTest < NotifyFcmTest
  def connect(server, options = {})
    NotifyFcm::Connection.new(server.url, { cert_store: TestTls.cert_store, open_timeout: 2, read_timeout: 2,
                                            write_timeout: 2 }.merge(options))
  end

  def json_server(&block)
    start_server { |request| block ? block.call(request) : [200, { 'Content-Type' => 'application/json' }, '{"ok":true}'] }
  end

  def test_NF_30_parse_accepts_only_absolute_https_urls
    assert_equal 'example.com', NotifyFcm::Connection.parse('https://example.com/x').host
    ['http://example.com', 'ftp://example.com', 'example.com', '', nil, 'https://', 'https:// bad', '/path'].each do |url|
      assert_raises(NotifyFcm::ConfigurationError, "#{url.inspect} should be refused") do
        NotifyFcm::Connection.parse(url)
      end
    end
  end

  def test_NF_30_post_sends_headers_and_body_and_returns_a_response
    server = json_server
    response = connect(server).post('/v1/x', { 'X-Test' => '1', 'Content-Type' => 'text/plain' }, 'payload')
    assert_equal 200, response.status
    assert_equal '{"ok":true}', response.body
    assert_equal 'application/json', response.headers['content-type']
    request = server.requests.first
    assert_equal ['POST', '/v1/x', 'payload'], [request.verb, request.path, request.body]
    assert_equal '1', request.headers['x-test']
    assert_equal "notify_fcm/#{NotifyFcm::VERSION}", request.headers['user-agent']
  end

  def test_NF_30_base_path_is_prefixed_and_an_empty_path_becomes_a_slash
    server = json_server
    NotifyFcm::Connection.new("#{server.url}/prefix/", cert_store: TestTls.cert_store).post('/a', {}, '')
    NotifyFcm::Connection.new(server.url, cert_store: TestTls.cert_store).post('', {}, '')
    assert_equal ['/prefix/a', '/'], server.requests.map(&:path)
  end

  def test_NF_30_keep_alive_reuses_one_tls_connection
    server = json_server
    connection = connect(server)
    3.times { connection.post('/x', {}, '{}') }
    assert_equal 1, server.connection_count
    connection.close
    connection.post('/x', {}, '{}')
    assert_equal 2, server.connection_count
    connection.close
  end

  def test_NF_30_close_is_safe_before_use_and_twice
    connection = connect(json_server)
    connection.close
    connection.post('/x', {}, '{}')
    connection.close
    connection.close
  end

  def test_NF_30_redirects_are_never_followed
    server = json_server { |_request| [302, { 'Location' => "https://127.0.0.1:1/elsewhere" }, ''] }
    response = connect(server).post('/x', {}, '{}')
    assert_equal 302, response.status
    assert_equal 1, server.requests.size
  end

  def test_NF_30_body_at_the_cap_is_accepted_and_one_byte_more_is_not
    limit = NotifyFcm::Connection::MAX_BODY_BYTES
    server = json_server { |request| [200, {}, 'a' * (request.path == '/at' ? limit : limit + 1)] }
    assert_equal limit, connect(server).post('/at', {}, '').body.bytesize
    error = assert_raises(NotifyFcm::TransportError) { connect(server).post('/over', {}, '') }
    assert_kind_of NotifyFcm::Connection::BodyTooLarge, error.original
  end

  def test_NF_30_gzip_responses_are_decoded
    require 'zlib'
    packed = Zlib.gzip('{"zipped":true}') if Zlib.respond_to?(:gzip)
    packed ||= begin
      io = StringIO.new
      writer = Zlib::GzipWriter.new(io)
      writer.write('{"zipped":true}')
      writer.close
      io.string
    end
    server = json_server { |_request| [200, { 'Content-Encoding' => 'gzip' }, packed] }
    assert_equal '{"zipped":true}', connect(server).post('/x', {}, '').body
  end

  def test_NF_30_untrusted_certificate_is_refused
    server = json_server
    error = assert_raises(NotifyFcm::TransportError) do
      NotifyFcm::Connection.new(server.url, open_timeout: 2, read_timeout: 2).post('/x', {}, '')
    end
    assert_kind_of OpenSSL::SSL::SSLError, error.original
  end

  def test_NF_31_every_low_level_failure_becomes_a_transport_error
    scenarios = { 'hangup' => :hangup, 'garbage' => TestServer::Raw.new("NOT HTTP\r\n\r\n"),
                  'truncated' => TestServer::Truncated.new(200, {}, 100, 'abc', 0),
                  'badlength' => TestServer::Raw.new("HTTP/1.1 200 OK\r\nContent-Length: abc\r\n\r\n"),
                  'gzip' => [200, { 'Content-Encoding' => 'gzip' }, 'not gzip'] }
    server = json_server { |request| scenarios.fetch(request.path[1..-1]) }
    scenarios.each_key do |name|
      error = assert_raises(NotifyFcm::TransportError, name) { connect(server).post("/#{name}", {}, '{}') }
      assert_includes error.message, '127.0.0.1'
      assert_includes error.message, error.original.class.to_s
      refute_nil error.original
    end
  end

  def test_NF_31_header_syntax_errors_and_the_status_already_read
    server = json_server { |_request| TestServer::Raw.new("HTTP/1.1 200 OK\r\nContent-Length: abc\r\n\r\n") }
    error = assert_raises(NotifyFcm::TransportError) { connect(server).post('/x', {}, '{}') }
    assert_kind_of Net::HTTPHeaderSyntaxError, error.original
    assert_equal 200, error.status
  end

  def test_NF_32_the_status_is_known_only_when_the_status_line_was_read
    cut = json_server { |_request| TestServer::Truncated.new(200, {}, 100, 'abc', 0) }
    assert_equal 200, assert_raises(NotifyFcm::TransportError) { connect(cut).post('/x', {}, '{}') }.status
    hangup = json_server { |_request| :hangup }
    assert_nil assert_raises(NotifyFcm::TransportError) { connect(hangup).post('/x', {}, '{}') }.status
  end

  def test_NF_31_a_body_shorter_than_content_length_is_an_error_even_when_net_http_ignores_eof
    server = json_server { |_request| TestServer::Truncated.new(200, {}, 10, 'abc', 0) }
    error = assert_raises(NotifyFcm::TransportError) { connect(server).post('/x', {}, '{}') }
    assert_match(/IOError|IncompleteBody|EOFError/, error.message)
  end

  def test_close_survives_a_connection_that_is_already_broken
    server = json_server
    connection = connect(server)
    connection.post('/x', {}, '{}')
    connection.instance_variable_get(:@http).instance_variable_get(:@socket).io.to_io.close
    connection.close
    connection.close
  end

  def test_NF_31_timeouts_and_refused_connections
    slow = json_server { |_request| sleep(0.6) && [200, {}, '{}'] }
    error = assert_raises(NotifyFcm::TransportError) { connect(slow, read_timeout: 0.2).post('/x', {}, '{}') }
    assert_kind_of Timeout::Error, error.original

    closed = json_server
    url = closed.url
    closed.stop
    error = assert_raises(NotifyFcm::TransportError) do
      NotifyFcm::Connection.new(url, cert_store: TestTls.cert_store, open_timeout: 1).post('/x', {}, '{}')
    end
    assert_kind_of SystemCallError, error.original
  end

  def test_NF_13_transport_errors_carry_no_cause
    server = json_server { |_request| :hangup }
    error = assert_raises(NotifyFcm::TransportError) { connect(server).post('/x', {}, '{}') }
    assert_nil error.cause if error.respond_to?(:cause)
  end

  def test_failed_connection_is_reopened_for_the_next_request
    server = json_server { |request| request.path == '/bad' ? :hangup : [200, {}, '{}'] }
    connection = connect(server)
    assert_raises(NotifyFcm::TransportError) { connection.post('/bad', {}, '{}') }
    assert_equal 200, connection.post('/good', {}, '{}').status
  end

  def test_timeout_setters_follow_net_http_capabilities
    expected = [:open_timeout, :read_timeout, :write_timeout].select { |name| Net::HTTP.method_defined?("#{name}=") }
    assert_equal expected, NotifyFcm::Connection::TIMEOUT_SETTERS
  end
end

# frozen_string_literal: true

require 'json'
require 'openssl'
require 'socket'
require 'uri'

# A minimal in-process HTTPS/1.1 server on 127.0.0.1 (TCPServer + OpenSSL::SSL::SSLServer) with keep-alive.
# The handler block receives a Request and returns [status, headers, body], or one of:
#   :hangup           close the connection without answering
#   TestServer::Truncated   announce a body, send part of it, close
#   TestServer::Raw         write the bytes as they are, close
# Handlers may sleep to simulate a slow server.
class TestServer
  Request = Struct.new(:verb, :path, :headers, :body, :connection) do
    def json
      JSON.parse(body, max_nesting: 101)
    end

    def form
      Hash[URI.decode_www_form(body)]
    end
  end
  # +stall+: seconds to hold the connection open after the partial body.
  Truncated = Struct.new(:status, :headers, :declared_length, :partial, :stall)
  Raw = Struct.new(:bytes)
  REASONS = { 200 => 'OK', 302 => 'Found', 400 => 'Bad Request', 401 => 'Unauthorized', 403 => 'Forbidden',
              404 => 'Not Found', 429 => 'Too Many Requests', 500 => 'Internal Server Error',
              502 => 'Bad Gateway', 503 => 'Service Unavailable' }.freeze

  attr_reader :port

  def initialize(ssl_context, &handler)
    @handler = handler
    @lock = Mutex.new
    @requests = []
    @clients = []
    @threads = []
    @errors = []
    @connections = 0
    @stopping = false
    @tcp = TCPServer.new('127.0.0.1', 0)
    @port = @tcp.addr[1]
    @listener = OpenSSL::SSL::SSLServer.new(@tcp, ssl_context)
    @listener.start_immediately = false
    @acceptor = spawn_thread { accept_loop }
  end

  def url
    "https://127.0.0.1:#{@port}"
  end

  # Every request received so far, in arrival order.
  def requests
    @lock.synchronize { @requests.dup }
  end

  # Exceptions raised by the handler (they are answered with 500, so tests assert that this stays empty).
  def errors
    @lock.synchronize { @errors.dup }
  end

  def connection_count
    @lock.synchronize { @connections }
  end

  def stop
    @stopping = true
    wake_acceptor
    @tcp.close unless @tcp.closed?
    join_or_kill(@acceptor)
    clients, threads = @lock.synchronize { [@clients.dup, @threads.dup] }
    clients.each { |client| interrupt(client) }
    threads.each { |thread| join_or_kill(thread) }
  end

  private

  # Closing a listening socket does not wake a thread blocked in accept on every Ruby; a connection does.
  def wake_acceptor
    TCPSocket.new('127.0.0.1', @port).close
  rescue SystemCallError, IOError
    nil
  end

  def join_or_kill(thread)
    thread.kill if thread && !thread.join(2)
  end

  def spawn_thread(&block)
    thread = Thread.new(&block)
    thread.report_on_exception = false if thread.respond_to?(:report_on_exception=)
    thread
  end

  def accept_loop
    loop do
      client = begin
        @listener.accept
      rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
        break
      end
      if @stopping
        close_quietly(client)
        break
      end
      @lock.synchronize do
        @clients << client
        @connections += 1
        id = @connections
        @threads << spawn_thread { serve(client, id) }
      end
    end
  end

  def serve(client, id)
    client.accept
    while (request = read_request(client, id))
      reply = call_handler(request)
      break unless write_reply(client, reply, request)
    end
  rescue OpenSSL::SSL::SSLError, IOError, SystemCallError
    nil
  ensure
    close_quietly(client)
  end

  def call_handler(request)
    @lock.synchronize { @requests << request }
    @handler.call(request)
  rescue StandardError => e
    @lock.synchronize { @errors << e }
    [500, {}, 'handler error']
  end

  def read_request(client, id)
    line = client.gets("\r\n")
    return nil if line.nil?
    verb, path = line.split(' ')
    headers = {}
    while (header = client.gets("\r\n")) && header != "\r\n"
      name, value = header.split(':', 2)
      headers[name.strip.downcase] = value.strip
    end
    length = headers['content-length'].to_i
    body = length > 0 ? client.read(length) : ''
    Request.new(verb, path, headers, body, id)
  end

  # Returns true when the connection can carry another request.
  def write_reply(client, reply, request)
    case reply
    when :hangup then false
    when Raw
      client.write(reply.bytes)
      false
    when Truncated
      write(client, reply.status, { 'Content-Length' => reply.declared_length.to_s }.merge(reply.headers), reply.partial)
      sleep(reply.stall)
      false
    else
      status, headers, body = reply
      write(client, status, { 'Content-Length' => body.bytesize.to_s }.merge(headers), body)
      request.headers['connection'] != 'close' && headers['Connection'].to_s.downcase != 'close'
    end
  end

  def write(client, status, headers, body)
    lines = headers.map { |name, value| "#{name}: #{value}\r\n" }.join
    client.write("HTTP/1.1 #{status} #{REASONS.fetch(status, 'Status')}\r\n#{lines}\r\n#{body}")
  end

  # Shuts the TCP socket down so that the thread blocked reading from it wakes up and closes its own SSL socket.
  # The SSL object itself is only ever touched by its serving thread (OpenSSL objects are not thread-safe, and old
  # Rubies crash when two threads use one).
  def interrupt(client)
    client.to_io.shutdown
  rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
    nil
  end

  def close_quietly(client)
    client.close
  rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
    nil
  end
end

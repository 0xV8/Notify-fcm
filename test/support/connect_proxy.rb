# frozen_string_literal: true

require 'socket'
require 'thread'

# A minimal HTTP proxy that supports CONNECT only: it records each request and tunnels the bytes to the requested
# host and port, as a real proxy does for HTTPS. In-process, on 127.0.0.1.
class ConnectProxy
  Request = Struct.new(:line, :headers)

  attr_reader :port

  # +refuse+ is a status line ("407 Proxy Authentication Required"): every CONNECT is answered with it.
  def initialize(refuse = nil)
    @refuse = refuse
    @lock = Mutex.new
    @requests = []
    @sockets = []
    @threads = []
    @stopping = false
    @server = TCPServer.new('127.0.0.1', 0)
    @port = @server.addr[1]
    @acceptor = spawn { accept_loop }
  end

  def url(credentials = nil)
    "http://#{credentials}#{credentials ? '@' : ''}127.0.0.1:#{@port}"
  end

  def requests
    @lock.synchronize { @requests.dup }
  end

  def stop
    @stopping = true
    begin
      TCPSocket.new('127.0.0.1', @port).close
    rescue SystemCallError, IOError
      nil
    end
    @server.close unless @server.closed?
    @lock.synchronize { @sockets.dup }.each { |socket| shutdown(socket) }
    ([@acceptor] + @lock.synchronize { @threads.dup }).each { |thread| thread.kill unless thread.join(2) }
  end

  private

  def spawn(&block)
    thread = Thread.new(&block)
    thread.report_on_exception = false if thread.respond_to?(:report_on_exception=)
    @lock.synchronize { @threads << thread }
    thread
  end

  def accept_loop
    loop do
      client = begin
        @server.accept
      rescue IOError, SystemCallError
        break
      end
      break if @stopping
      @lock.synchronize { @sockets << client }
      spawn { tunnel(client) }
    end
  end

  def tunnel(client)
    request = read_request(client)
    @lock.synchronize { @requests << request }
    if @refuse
      client.write("HTTP/1.1 #{@refuse}\r\nContent-Length: 0\r\n\r\n")
      return
    end
    host, port = request.line.split(' ')[1].split(':')
    upstream = TCPSocket.new(host, port.to_i)
    @lock.synchronize { @sockets << upstream }
    client.write("HTTP/1.1 200 Connection Established\r\n\r\n")
    pipe(client, upstream)
  rescue IOError, SystemCallError
    nil
  ensure
    [client, upstream].each { |socket| close(socket) }
  end

  def read_request(client)
    line = client.gets("\r\n").to_s.strip
    headers = {}
    while (header = client.gets("\r\n")) && header != "\r\n"
      name, value = header.split(':', 2)
      headers[name.strip.downcase] = value.strip
    end
    Request.new(line, headers)
  end

  def pipe(left, right)
    loop do
      ready = IO.select([left, right], nil, nil, 5)
      break if ready.nil?
      ready[0].each do |source|
        data = source.readpartial(16_384)
        (source.equal?(left) ? right : left).write(data)
      end
    end
  rescue EOFError, IOError, SystemCallError
    nil
  end

  def shutdown(socket)
    socket.shutdown
  rescue IOError, SystemCallError
    nil
  end

  def close(socket)
    socket.close if socket && !socket.closed?
  rescue IOError, SystemCallError
    nil
  end
end

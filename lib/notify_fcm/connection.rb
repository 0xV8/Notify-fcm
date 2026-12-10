# frozen_string_literal: true

module NotifyFcm
  # One HTTPS connection (Net::HTTP, keep-alive) to a single https base URL. Not thread-safe: one per thread.
  class Connection
    MAX_BODY_BYTES = 1024 * 1024
    USER_AGENT = "notify_fcm/#{VERSION}"
    Response = Struct.new(:status, :headers, :body)

    class BodyTooLarge < StandardError; end
    class IncompleteBody < StandardError; end

    TRANSPORT_ERRORS = [
      Timeout::Error, SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError,
      Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, Net::ProtocolError, Zlib::Error, BodyTooLarge, IncompleteBody
    ].freeze

    # Compatibility point: Net::HTTP#write_timeout= exists from Ruby 2.6 only.
    TIMEOUT_SETTERS = [:open_timeout, :read_timeout, :write_timeout].select do |name|
      Net::HTTP.method_defined?("#{name}=")
    end.freeze

    # Compatibility point: probed like the timeouts above (the setter is not on every supported Ruby).
    KEEP_ALIVE_SETTERS = [:keep_alive_timeout].select { |name| Net::HTTP.method_defined?("#{name}=") }.freeze
    # An idle connection is reused only within this many seconds of its last use (NF-55).
    IDLE_SECONDS = 30
    PROXY_MESSAGE = 'proxy must be nil, false or an http://[user:password@]host:port URL'

    # A store that trusts exactly +ca_file+ and +ca_path+ (the system CAs are not added, as with Net::HTTP's own ca_file),
    # built once (NF-56); nil when neither is given.
    # Raises ConfigurationError when the file or directory cannot be read.
    def self.build_store(ca_file, ca_path)
      return nil if ca_file.nil? && ca_path.nil?
      raise ConfigurationError, 'ca_file does not name a file' unless ca_file.nil? || File.file?(ca_file)
      raise ConfigurationError, 'ca_path does not name a readable directory' unless ca_path.nil? || listable?(ca_path)
      load_store(OpenSSL::X509::Store.new, ca_file, ca_path)
    end

    # A directory the process can list and search (a root process can open any directory).
    def self.listable?(path)
      File.directory?(path) && File.readable?(path) && File.executable?(path)
    end

    # The store is loaded outside the rescue block so that no cause is attached to the error.
    def self.load_store(store, ca_file, ca_path)
      loaded = begin
        store.add_file(ca_file) unless ca_file.nil?
        store.add_path(ca_path) unless ca_path.nil?
        true
      rescue OpenSSL::X509::StoreError
        false
      end
      raise ConfigurationError, 'ca_file or ca_path could not be read' unless loaded
      store
    end

    # The proxy arguments of Net::HTTP.new for the +proxy+ option: none (Net::HTTP's environment handling) for nil,
    # an explicit "no proxy" for false, or host, port and the decoded credentials of an http URL.
    def self.proxy_arguments(proxy)
      return [] if proxy.nil?
      return [nil] if proxy == false
      uri = parse_proxy(proxy)
      [uri.hostname, uri.port, unescape(uri.user), unescape(uri.password)]
    end

    def self.parse_proxy(proxy)
      uri = begin
        URI.parse(proxy.to_s)
      rescue URI::InvalidURIError
        nil
      end
      valid = proxy.is_a?(String) && uri.is_a?(URI::HTTP) && uri.scheme == 'http' && !uri.host.to_s.empty?
      raise ConfigurationError, PROXY_MESSAGE unless valid
      uri
    end

    # Percent-decoding only (a "+" stays a plus), as credentials in a URL are written.
    def self.unescape(text)
      text && text.gsub(/%\h\h/) { |escaped| [escaped[1, 2].hex].pack('C') }
    end

    # Returns the parsed URI, or raises ConfigurationError unless +url+ is an absolute https URL.
    def self.parse(url)
      uri = begin
        URI.parse(url.to_s)
      rescue URI::InvalidURIError
        nil
      end
      valid = uri.is_a?(URI::HTTPS) && !uri.host.nil? && !uri.host.empty?
      raise ConfigurationError, 'URL must be an absolute https URL' unless valid
      uri
    end

    # +options+: :cert_store, :proxy (Net::HTTP.new arguments), :open_timeout, :read_timeout, :write_timeout.
    def initialize(url, options = {})
      @uri = self.class.parse(url)
      @options = options
      @base_path = @uri.path.sub(%r{/+\z}, '')
      @http = nil
      @status_read = nil
      @reusable = false
    end

    # No secret (the proxy password lives in the options) appears in the inspect of a connection.
    def inspect
      "#<#{self.class} #{@uri.host}>"
    end

    # True when the last request got a complete response that did not ask to close the connection, so the connection
    # can serve another request (NF-55).
    def reusable?
      @reusable
    end

    # POSTs +body+ to +path+ (relative to the URL's own path). Redirects are never followed.
    def post(path, headers, body)
      request = Net::HTTP::Post.new(request_path(path))
      request['User-Agent'] = USER_AGENT
      headers.each { |name, value| request[name] = value }
      request.body = body
      perform(request)
    end

    def close
      http = @http
      @http = nil
      return unless http && http.started?
      begin
        http.finish
      rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
        # Best effort: the socket may already be broken, and there is nothing left to do about it.
      end
    end

    private

    def request_path(path)
      full = @base_path + path
      full.empty? ? '/' : full
    end

    # The TransportError is raised after the rescue block so that it carries no cause.
    def perform(request)
      failure = nil
      response = begin
        exchange(request)
      rescue *TRANSPORT_ERRORS => e
        failure = e
        nil
      end
      return response if failure.nil?
      close
      raise TransportError.new("#{failure.class} while contacting #{@uri.host}", failure, @status_read)
    end

    def exchange(request)
      @status_read = nil
      @reusable = false
      body = String.new
      headers = {}
      status = nil
      declared = nil
      closing = nil
      connection.request(request) do |response|
        status = response.code.to_i
        @status_read = status
        # Read before the body: Net::HTTP drops Content-Encoding once it decodes the body, and a decoded body
        # no longer matches Content-Length.
        declared = response['content-length'] if response['content-encoding'].nil?
        response.each_header { |name, value| headers[name] = value }
        closing = response['connection'].to_s =~ /close/i
        response.read_body do |chunk|
          body << chunk
          raise BodyTooLarge, 'response body too large' if body.bytesize > MAX_BODY_BYTES
        end
      end
      # Net::HTTP ignores EOF by default, so a body that ends before Content-Length would look complete.
      raise IncompleteBody, 'response body shorter than Content-Length' if declared && body.bytesize < declared.to_i
      @reusable = !closing
      Response.new(status, headers, NotifyFcm.utf8_text(body.force_encoding(Encoding::UTF_8)))
    end

    def connection
      @http ||= build_http
      @http.start unless @http.started?
      @http
    end

    def build_http
      http = Net::HTTP.new(@uri.hostname, @uri.port, *@options.fetch(:proxy, []))
      http.use_ssl = true
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      http.cert_store = @options[:cert_store] if @options[:cert_store]
      TIMEOUT_SETTERS.each { |name| http.public_send("#{name}=", @options[name]) }
      KEEP_ALIVE_SETTERS.each { |name| http.public_send("#{name}=", IDLE_SECONDS) }
      http
    end
  end
end
